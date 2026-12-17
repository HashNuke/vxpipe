defmodule Vxpipe.Console.Integration.DataRequestReceiverTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Examples.DataRequestReceiver, as: Receiver

  @moduletag :integration
  @moduletag capture_log: true
  @endpoint "234f0ee6-f751-46ba-aa0d-9e2eaac5c321"
  @id "84c6848e-dab5-4807-92e2-d38fb3b41cdb"

  test "a real HTTP callback precedes acknowledgement, redelivery posts only after an uncertain result" do
    {public, key} = :crypto.generate_key(:eddsa, :ed25519)
    token = "vxd_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    seen = start_supervised!({Agent, fn -> %{} end})
    callback = serve(:callback, {__MODULE__, {self(), token}})

    receiver =
      serve(
        :receiver,
        {Receiver,
         Receiver.init(
           tenant: "demo",
           endpoint_id: @endpoint,
           public_keys: ["whpk_" <> Base.encode64(public)],
           callback_token: token,
           origin: callback,
           seen: seen
         )}
      )

    expiry = DateTime.utc_now() |> DateTime.add(120) |> DateTime.to_iso8601()
    raw = JSON.encode!(%{request_id: @id, tenant: "demo", expires_at: expiry})

    {:ok, headers} =
      Vxpipe.Calls.DataRequestSignature.headers(
        @endpoint,
        @id,
        raw,
        [key],
        System.system_time(:second)
      )

    send_body = fn -> post(receiver, headers, raw) end
    first = Task.async(send_body)
    assert_receive {:callback, server, "/api/data-requests/" <> @id, true, values}, 2_000
    assert values["crm_info"]["acquired"] and not values["customer"]["marketing_opt_in"]
    assert send_body.() == 503
    send(server, {:respond, 503})
    assert Task.await(first) == 503
    # Fill the other slots after the first callback has failed.
    Agent.update(seen, fn entries ->
      Enum.reduce(
        1..1023,
        entries,
        &Map.put(&2, &1, {:other, :done, DateTime.add(DateTime.utc_now(), 60)})
      )
    end)

    retry = Task.async(send_body)
    assert_receive {:callback, server, _, true, ^values}, 2_000
    send(server, {:respond, 202})
    assert Task.await(retry) == 204
    assert send_body.() == 204
    assert post(receiver, headers, raw <> " ") == 400

    {:ok, other} =
      Vxpipe.Calls.DataRequestSignature.headers(
        @endpoint,
        @id,
        raw <> " ",
        [key],
        System.system_time(:second)
      )

    assert post(receiver, other, raw <> " ") == 409
    refute_received {:callback, _, _, _, _}

    # Simulate the deadline passing while a callback is still on the wire.
    Agent.update(seen, &Map.delete(&1, @id))
    late = Task.async(send_body)
    assert_receive {:callback, server, _, true, ^values}, 2_000

    Agent.update(seen, fn entries ->
      entries
      |> Map.delete(@id)
      |> Map.put(:new, {:other, :done, DateTime.add(DateTime.utc_now(), 60)})
    end)

    send(server, {:respond, 202})
    assert Task.await(late) == 204
    assert Agent.get(seen, &map_size/1) == 1024
    refute Agent.get(seen, &Map.has_key?(&1, @id))
  end

  def init(state), do: state

  def call(conn, {owner, token}) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    authorized = Plug.Conn.get_req_header(conn, "authorization") == ["Bearer " <> token]

    send(
      owner,
      {:callback, self(), conn.request_path, authorized, JSON.decode!(body)["variables"]}
    )

    receive do
      {:respond, status} -> Plug.Conn.send_resp(conn, status, "")
    after
      2_000 -> Plug.Conn.send_resp(conn, 504, "")
    end
  end

  defp serve(id, plug) do
    server =
      start_supervised!({Bandit, plug: plug, ip: {127, 0, 0, 1}, port: 0, startup_log: false},
        id: id
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}"
  end

  defp post(origin, headers, raw) do
    {:ok, response} = Req.post(origin <> "/crm", headers: headers, body: raw, retry: false)
    response.status
  end
end
