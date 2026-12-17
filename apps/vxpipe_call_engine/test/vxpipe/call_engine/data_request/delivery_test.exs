defmodule Vxpipe.CallEngine.DataRequest.DeliveryTest do
  use ExUnit.Case, async: true
  import Vxpipe.CallEngine.DataRequestFixture
  alias Vxpipe.CallEngine.CallVariables
  alias Vxpipe.CallEngine.DataRequest.Delivery

  def register(opts, attempt) do
    send(self(), {:registered, attempt.id})
    Map.get(opts, :register, {:ok, %{caller_id_name: "Test caller", response_token: "fixture"}})
  end

  def sign(opts, pin, id, body, time) do
    send(self(), {:signed, pin.id, id, body, time})
    Map.get(opts, :sign, fn -> {:ok, [{"webhook-id", id}, {"test-time", time}]} end).()
  end

  defp reserve(opts \\ %{}) do
    {writer, ctx, _} = data_room(data_request_source: {__MODULE__, opts})
    {:dispatch, attempt} = CallVariables.request_data(writer, ctx)
    {writer, %{attempt | caller_messages: ["Hello"]}}
  end

  defp options(response) do
    [
      resolver: fn "example.com" -> {:ok, [{93, 184, 216, 34}]} end,
      transport: fn _, _, _, headers, body, _ ->
        send(self(), {:post, headers, body})
        response.()
      end,
      timestamp: fn -> System.unique_integer([:positive, :monotonic]) end,
      pause: fn delay -> send(self(), {:paused, delay}) end
    ]
  end

  defp respond(writer, attempt) do
    auth = callback(attempt, attempt.binding.destination)

    assert {:ok, _} =
             CallVariables.patch(writer, auth, attempt.id, %{"customer" => %{"found" => true}})
  end

  test "registers once then re-signs identical bytes with bounded jitter until acknowledged" do
    {writer, attempt} = reserve()
    id = attempt.id
    for status <- [429, 503, 204], do: send(self(), {:response, status})

    opts =
      options(fn ->
        receive do
          {:response, code} -> {:ok, code}
        end
      end)

    assert :accepted = Delivery.run(attempt, opts)
    assert_received {:registered, ^id}

    destination = attempt.binding.destination.id
    assert_received {:signed, ^destination, ^id, body, first}
    assert_received {:post, [{"webhook-id", ^id}, {"test-time", ^first}], ^body}

    assert %{"request_id" => ^id, "caller" => %{"name" => "Test caller", "messages" => ["Hello"]}} =
             JSON.decode!(body)

    assert_received {:paused, initial}
    assert initial in 1_000..1_250
    assert_received {:signed, ^destination, ^id, ^body, second}
    assert_received {:post, [{"webhook-id", ^id}, {"test-time", ^second}], ^body}
    assert_received {:paused, final}
    assert final in 2_000..2_500
    assert_received {:signed, ^destination, ^id, ^body, third}
    assert_received {:post, [{"webhook-id", ^id}, {"test-time", ^third}], ^body}
    assert first < second and second < third
    refute_received {:registered, _}
    refute_received {:post, _, _}
    respond(writer, attempt)
  end

  test "a real response during failed delivery prevents any further send" do
    {writer, attempt} = reserve()

    opts =
      options(fn ->
        respond(writer, attempt)
        {:error, :timeout}
      end)

    assert :stopped = Delivery.run(attempt, opts)
    assert_received {:post, _, _}
    refute_received {:paused, _}
    refute_received {:post, _, _}
  end

  test "settlement during DNS prevents a send even on the first attempt" do
    {writer, attempt} = reserve()

    opts =
      Keyword.put(options(fn -> {:ok, 200} end), :resolver, fn _ ->
        respond(writer, attempt)
        {:ok, [{93, 184, 216, 34}]}
      end)

    assert :stopped = Delivery.run(attempt, opts)
    refute_received {:post, _, _}
  end

  test "a caller replacement while signing prevents a send" do
    {writer, attempt} =
      reserve(%{
        sign: fn ->
          {writer, caller} = Process.get(:replace)
          :ok = CallVariables.caller_connection(writer, caller, :attach, "c", make_ref())
          {:ok, []}
        end
      })

    Process.put(:replace, {writer, attempt.caller_id})
    assert :stopped = Delivery.run(attempt, options(fn -> {:ok, 200} end))
    assert_received {:signed, _, _, _, _}
    refute_received {:post, _, _}
  end

  test "incomplete and oversized payloads do not get signed" do
    {_, attempt} = reserve()

    for messages <- [nil, [:binary.copy("a", 262_144)]] do
      assert :failed =
               Delivery.run(%{attempt | caller_messages: messages}, options(fn -> {:ok, 200} end))
    end

    refute_received {:signed, _, _, _, _}
    refute_received {:post, _, _}
  end

  test "a failed registration never sends caller data" do
    {_, attempt} = reserve(%{register: {:error, :unavailable}})
    assert :failed = Delivery.run(attempt, options(fn -> {:ok, 200} end))
    refute_received {:signed, _, _, _, _}
    refute_received {:post, _, _}
  end

  test "stops when the destination is disabled while backing off" do
    {writer, attempt} = reserve()

    opts =
      Keyword.put(options(fn -> {:error, :timeout} end), :pause, fn _ ->
        GenServer.call(writer, {:disable_destination, attempt.binding.destination.id})
      end)

    assert :stopped = Delivery.run(attempt, opts)
    assert_received {:post, _, _}
    refute_received {:post, _, _}
  end

  test "does not send after the signer reports a stale pin" do
    {writer, attempt} = reserve(%{sign: fn -> {:error, :revoked} end})
    assert :stopped = Delivery.run(attempt, options(fn -> {:ok, 200} end))
    refute_received {:post, _, _}
    auth = callback(attempt, attempt.binding.destination)

    assert {:error, :forbidden} =
             CallVariables.patch(writer, auth, attempt.id, %{"customer" => %{"found" => true}})
  end

  @tag :capture_log
  test "resolver exits and exceptions retry within the same budget before signing" do
    {_, attempt} = reserve()
    lookups = :atomics.new(1, [])

    resolve = fn "example.com" ->
      case :atomics.add_get(lookups, 1, 1) do
        1 -> exit(:resolver_unavailable)
        2 -> raise "resolver unavailable"
        3 -> {:ok, [{93, 184, 216, 34}]}
      end
    end

    opts = Keyword.put(options(fn -> {:ok, 204} end), :resolver, resolve)
    assert :accepted = Delivery.run(attempt, opts)
    assert_received {:paused, initial}
    assert initial in 1_000..1_250
    assert_received {:paused, final}
    assert final in 2_000..2_500
    assert_received {:signed, _, _, _, _}
    refute_received {:signed, _, _, _, _}
    assert_received {:post, _, _}
    refute_received {:post, _, _}
  end

  test "writer shutdown during revocation still stops a withdrawn delivery" do
    {writer, attempt} =
      reserve(%{
        sign: fn ->
          GenServer.stop(Process.get(:revoked_writer))
          {:error, :revoked}
        end
      })

    Process.put(:revoked_writer, writer)
    monitor = Process.monitor(writer)
    assert :stopped = Delivery.run(attempt, options(fn -> {:ok, 200} end))
    assert_receive {:DOWN, ^monitor, :process, ^writer, :normal}
    refute_received {:paused, _}
    refute_received {:post, _, _}
  end

  test "transport exhaustion reports failure without revoking a possible response" do
    {writer, attempt} = reserve()
    assert :failed = Delivery.run(attempt, options(fn -> {:error, :timeout} end))
    for _ <- 1..3, do: assert_received({:post, _, _})
    refute_received {:post, _, _}
    respond(writer, attempt)
  end

  test "permanent TLS, protocol and unrecognized errors never repeat a POST" do
    {_, attempt} = reserve()

    for failure <- [
          {:error, %Mint.TransportError{reason: {:tls_alert, {:unknown_ca, ~c"unknown CA"}}}},
          {:error, :conn, %Mint.HTTPError{reason: :invalid_header}, []},
          {:error, :conn, %Mint.TransportError{reason: :protocol_not_negotiated}},
          {:error, :unexpected}
        ] do
      assert :failed = Delivery.run(attempt, options(fn -> failure end))
      assert_received {:post, _, _}
      refute_received {:paused, _}
      refute_received {:post, _, _}
    end
  end

  test "transient connect, request and receive errors all permit redelivery" do
    {_, attempt} = reserve()

    for failure <- [
          {:error, %Mint.TransportError{reason: :econnrefused}},
          {:error, :conn, %Mint.TransportError{reason: :econnreset}},
          {:error, :conn, %Mint.TransportError{reason: :closed}, []}
        ],
        do: send(self(), {:failure, failure})

    assert :failed =
             Delivery.run(
               attempt,
               options(fn ->
                 receive do
                   {:failure, failure} -> failure
                 end
               end)
             )

    for _ <- 1..3, do: assert_received({:post, _, _})
  end

  test "permanent HTTP refusal is terminal for network redelivery" do
    {_, attempt} = reserve()
    assert :failed = Delivery.run(attempt, options(fn -> {:ok, 403} end))
    assert_received {:post, _, _}
    refute_received {:paused, _}
    refute_received {:post, _, _}
  end
end
