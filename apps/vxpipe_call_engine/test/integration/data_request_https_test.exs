defmodule Vxpipe.CallEngine.Integration.DataRequestHTTPSTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.DataRequest.Webhook

  @moduletag :integration
  @moduletag :capture_log

  @pinned {93, 184, 216, 34}
  @loopback {127, 0, 0, 1}
  @body ~s({"word":"café", "amount":3.0})
  @path "/crm/a%20b?format=json"

  setup_all do
    key = [digest: :sha256, key: {:rsa, 2_048, 65_537}]
    san = {:Extension, {2, 5, 29, 17}, false, [dNSName: ~c"crm.invalid"]}
    tls = :public_key.pkix_test_data(%{root: key, peer: key ++ [extensions: [san]]})
    %{tls: tls}
  end

  test "authenticates the original host before signing the exact body on the pinned socket", c do
    {port, opts} = serve(c.tls, "HTTP/1.1 204 No Content\r\n\r\n")

    signer = fn ->
      assert_received :authenticated
      {:ok, [{"webhook-id", "lookup-1"}, {"content-type", "application/json"}]}
    end

    assert :accepted = Webhook.post(url(port), signer, @body, opts)
    assert_receive {:received, request}, 2_000
    [headers, body] = :binary.split(request, "\r\n\r\n")
    assert body == @body
    [request_line | headers] = String.split(headers, "\r\n")
    assert request_line == "POST #{@path} HTTP/1.1"
    assert "host: crm.invalid:#{port}" in headers
    assert "webhook-id: lookup-1" in headers
    assert "content-length: #{byte_size(@body)}" in headers
  end

  test "a certificate for another name never reaches signing or the request body", c do
    {port, opts} = serve(c.tls, "")
    signer = fn -> flunk("signed without authenticating the configured destination") end
    assert :rejected = Webhook.post(url(port, "other.invalid"), signer, @body, opts)
    assert_receive :no_request, 2_000
    refute_received :authenticated
  end

  test "withdrawal after a successful handshake closes the connection without a POST", c do
    {port, opts} = serve(c.tls, "")

    signer = fn ->
      assert_received :authenticated
      :stopped
    end

    assert :stopped = Webhook.post(url(port), signer, @body, opts)
    assert_receive :no_request, 2_000
  end

  test "the real transport rejects redirects and bounds streamed bodies and headers", c do
    for {response, result} <- [
          {"HTTP/1.1 307 Temporary Redirect\r\nLocation: /other\r\nContent-Length: 0\r\n\r\n",
           :rejected},
          {"HTTP/1.1 503 Unavailable\r\nContent-Length: 0\r\n\r\n", :retry},
          {"HTTP/1.1 200 OK\r\nContent-Length: 65537\r\n\r\n" <> :binary.copy("a", 65537),
           :rejected},
          {"HTTP/1.1 200 OK\r\nX-Long: " <>
             :binary.copy("a", 16384) <> "\r\nContent-Length: 0\r\n\r\n", :rejected}
        ] do
      {port, opts} = serve(c.tls, response)
      assert ^result = Webhook.post(url(port), [], @body, opts)
      assert_receive {:received, _}, 2_000
    end
  end

  defp url(port, host \\ "crm.invalid"), do: "https://#{host}:#{port}#{@path}"

  defp serve(tls, response) do
    params = [mode: :binary, active: false, ip: @loopback, verify: :verify_none]
    {:ok, listener} = :ssl.listen(0, params ++ Keyword.take(tls, [:cert, :key]))
    {:ok, {_, port}} = :ssl.sockname(listener)
    observer = self()
    start_supervised!({Task, fn -> accept(listener, observer, response) end}, id: make_ref())

    # Swap the destination only at connect, after the production DNS and IP checks.
    connect = fn :https, @pinned, ^port, opts ->
      transport =
        Keyword.put(
          Keyword.fetch!(opts, :transport_opts),
          :cacerts,
          Keyword.fetch!(tls, :cacerts)
        )

      with {:ok, _} = ok <-
             Mint.HTTP1.connect(
               :https,
               @loopback,
               port,
               Keyword.put(opts, :transport_opts, transport)
             ) do
        send(observer, :authenticated)
        ok
      end
    end

    {port, [transport: {:mint, connect}, resolver: fn _ -> {:ok, [@pinned]} end]}
  end

  defp accept(listener, observer, response) do
    {:ok, transport} = :ssl.transport_accept(listener, 4_000)

    with {:ok, socket} <- :ssl.handshake(transport, 4_000),
         {:ok, request} <- read_request(socket, "") do
      send(observer, {:received, request})
      :ssl.send(socket, response)
      :ssl.close(socket)
    else
      {:error, _} -> send(observer, :no_request)
    end
  after
    :ssl.close(listener)
  end

  defp read_request(socket, data) do
    if String.ends_with?(data, @body) do
      {:ok, data}
    else
      case :ssl.recv(socket, 0, 4_000) do
        {:ok, bytes} -> read_request(socket, data <> bytes)
        error when data == "" -> error
        _ -> {:ok, data}
      end
    end
  end
end
