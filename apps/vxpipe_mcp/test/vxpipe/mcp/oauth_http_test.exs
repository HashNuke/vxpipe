defmodule Vxpipe.MCP.OAuthHttpTest do
  use ExUnit.Case, async: false

  alias Vxpipe.MCP.{DiscoveryIO, OAuthHttp, OAuthHttpClient}

  @loopback {127, 0, 0, 1}

  setup_all do
    dir = Path.join(System.tmp_dir!(), "vxpipe-oauth-tls-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    ca_key = Path.join(dir, "ca_key.pem")
    ca_cert = Path.join(dir, "ca_cert.pem")
    key = Path.join(dir, "key.pem")
    csr = Path.join(dir, "req.csr")
    cert = Path.join(dir, "cert.pem")
    ext = Path.join(dir, "ext.cnf")

    File.write!(ext, """
    subjectAltName=DNS:localhost,IP:127.0.0.1
    basicConstraints=CA:FALSE
    keyUsage=digitalSignature,keyEncipherment
    extendedKeyUsage=serverAuth
    """)

    {_out, 0} =
      System.cmd("openssl", [
        "req",
        "-x509",
        "-newkey",
        "rsa:2048",
        "-keyout",
        ca_key,
        "-out",
        ca_cert,
        "-days",
        "1",
        "-nodes",
        "-subj",
        "/CN=vxpipe-test-ca",
        "-addext",
        "basicConstraints=critical,CA:TRUE",
        "-addext",
        "keyUsage=critical,keyCertSign,cRLSign,digitalSignature"
      ])

    {_out, 0} =
      System.cmd("openssl", [
        "req",
        "-newkey",
        "rsa:2048",
        "-keyout",
        key,
        "-out",
        csr,
        "-nodes",
        "-subj",
        "/CN=localhost"
      ])

    {_out, 0} =
      System.cmd("openssl", [
        "x509",
        "-req",
        "-in",
        csr,
        "-CA",
        ca_cert,
        "-CAkey",
        ca_key,
        "-CAcreateserial",
        "-out",
        cert,
        "-days",
        "1",
        "-extfile",
        ext
      ])

    der =
      ca_cert
      |> File.read!()
      |> :public_key.pem_decode()
      |> Enum.find_value(fn {:Certificate, der, _} -> der end)

    assert is_binary(der)
    %{cacerts: [der], certfile: cert, keyfile: key}
  end

  test "private token destination never reaches the transport" do
    owner = self()

    options = [
      dns_resolver: fn _, _ -> {:ok, [{127, 0, 0, 1}]} end,
      request_fun: fn _, _, _, _ ->
        send(owner, :transport_reached)
        {:error, :fixture}
      end
    ]

    assert {:error, :non_public_address} =
             OAuthHttp.request(:post, "https://auth.example.test/token", [], "body", options)

    refute_received :transport_reached
  end

  test "private metadata destination fails closed before HTTP" do
    options = [
      dns_resolver: fn _, _ -> {:ok, [{127, 0, 0, 1}]} end,
      http_client: fn _, _, _ -> {:ok, %{status: 200, headers: [], body: "{}"}} end
    ]

    assert {:error, {:metadata_fetch_error, :non_public_address}} =
             OAuthHttp.fetch(
               "https://auth.example.test/.well-known/oauth-authorization-server",
               options
             )
  end

  test "cross-origin metadata redirect is rejected without following" do
    owner = self()

    options = [
      dns_resolver: fn _, _ -> {:ok, [{93, 184, 216, 34}]} end,
      http_client: fn uri, _, _ ->
        send(owner, {:fetched, URI.to_string(uri)})

        {:ok,
         %{
           status: 302,
           headers: [{"location", "https://other.example.test/metadata"}],
           body: ""
         }}
      end
    ]

    assert {:error, {:metadata_fetch_error, :cross_origin_redirect}} =
             OAuthHttp.fetch(
               "https://auth.example.test/.well-known/oauth-authorization-server",
               options
             )

    assert_receive {:fetched, _}
    refute_received {:fetched, "https://other.example.test/metadata"}
  end

  test "oversized token response is rejected" do
    options = [
      dns_resolver: fn _, _ -> {:ok, [{93, 184, 216, 34}]} end,
      request_fun: fn _, _, _, _ ->
        {:ok,
         {{~c"HTTP/1.1", 200, ~c"OK"}, [{~c"content-length", ~c"3"}],
          String.duplicate("x", 65_537)}}
      end,
      max_response_bytes: 65_536
    ]

    assert {:error, :response_too_large} =
             OAuthHttp.request(:post, "https://auth.example.test/token", [], "body", options)
  end

  test "pinned production GET succeeds over real local TLS", %{cacerts: cacerts} = fixture do
    {port, listen} = listen_tls(fixture)
    owner = self()

    server =
      spawn(fn ->
        accept_respond(listen, fn request ->
          send(owner, {:tls_request, request.method, request.target, request.headers})
          {200, [{"content-type", "application/json"}], ~s({"issuer":"https://localhost"})}
        end)
      end)

    uri = %URI{scheme: "https", host: "localhost", port: port, path: "/.well-known/openid"}

    assert {:ok, %{status: 200, headers: headers, body: body}} =
             OAuthHttpClient.get(uri, @loopback, get_opts(cacerts))

    assert body == ~s({"issuer":"https://localhost"})
    assert {"content-type", "application/json"} in headers
    assert_receive {:tls_request, "GET", "/.well-known/openid", request_headers}
    assert Enum.any?(request_headers, &match?({"host", "localhost:" <> _}, &1))

    ref = Process.monitor(server)
    assert_receive {:DOWN, ^ref, :process, ^server, _}, 5_000
  end

  test "real wire GET through the policy boundary honors injected DNS and SNI host",
       %{cacerts: cacerts} = fixture do
    {port, listen} = listen_tls(fixture)
    owner = self()

    server =
      spawn(fn ->
        accept_respond(listen, fn request ->
          send(owner, {:tls_request, request.method, request.target, request.headers})
          {200, [{"content-type", "application/json"}], ~s({"ok":true})}
        end)
      end)

    options = [
      dns_resolver: fn _host, _timeout -> {:ok, [@loopback]} end,
      allowed_private_hosts: ["localhost"],
      cacerts: cacerts,
      connect_timeout_ms: 2_000,
      request_timeout_ms: 5_000
    ]

    assert {:ok, {{~c"HTTP/1.1", 200, _}, _headers, body}} =
             OAuthHttp.request(:get, "https://localhost:#{port}/metadata", [], nil, options)

    assert IO.iodata_to_binary(body) == ~s({"ok":true})
    assert_receive {:tls_request, "GET", "/metadata", request_headers}
    assert Enum.any?(request_headers, &match?({"host", "localhost:" <> _}, &1))

    ref = Process.monitor(server)
    assert_receive {:DOWN, ^ref, :process, ^server, _}, 5_000
  end

  test "real wire POST token succeeds over pinned TLS", %{cacerts: cacerts} = fixture do
    {port, listen} = listen_tls(fixture)
    owner = self()
    credential = "synthetic-post-credential-#{System.unique_integer([:positive])}"
    body = ~s({"grant_type":"client_credentials","client_secret":"#{credential}"})

    server =
      spawn(fn ->
        accept_respond(listen, fn request ->
          send(
            owner,
            {:tls_request, request.method, request.target, request.headers, request.body}
          )

          if request.body == body do
            {200, [{"content-type", "application/json"}],
             ~s({"access_token":"wire-token","token_type":"Bearer"})}
          else
            {401, [{"content-type", "application/json"}], ~s({"error":"invalid_client"})}
          end
        end)
      end)

    options = [
      dns_resolver: fn _host, _timeout -> {:ok, [@loopback]} end,
      allowed_private_hosts: ["localhost"],
      cacerts: cacerts,
      connect_timeout_ms: 2_000,
      request_timeout_ms: 5_000
    ]

    assert {:ok, {{~c"HTTP/1.1", 200, _}, _headers, response_body}} =
             OAuthHttp.request(
               :post,
               "https://localhost:#{port}/token",
               [{"content-type", "application/json"}],
               body,
               options
             )

    assert IO.iodata_to_binary(response_body) =~ "wire-token"
    assert_receive {:tls_request, "POST", "/token", request_headers, request_body}
    assert request_body == body
    assert request_body =~ credential
    assert Enum.any?(request_headers, &match?({"content-type", "application/json"}, &1))

    ref = Process.monitor(server)
    assert_receive {:DOWN, ^ref, :process, ^server, _}, 5_000
  end

  test "slow TLS origin is bounded by the read deadline, refused ports fail fast",
       %{cacerts: cacerts} = fixture do
    {hang_port, hang_listen} = listen_tls(fixture)

    hang =
      spawn(fn ->
        {:ok, raw} = :ssl.transport_accept(hang_listen)
        {:ok, _tls} = :ssl.handshake(raw, 5_000)
        Process.sleep(60_000)
      end)

    hang_uri = %URI{scheme: "https", host: "localhost", port: hang_port, path: "/slow"}

    started = System.monotonic_time(:millisecond)

    assert {:error, :fetch_failed} =
             OAuthHttpClient.get(hang_uri, @loopback, get_opts(cacerts, request_timeout_ms: 300))

    assert System.monotonic_time(:millisecond) - started < 10_000

    {:ok, closed_listen} = :gen_tcp.listen(0, ip: @loopback)
    {:ok, closed_port} = :inet.port(closed_listen)
    :ok = :gen_tcp.close(closed_listen)
    closed_uri = %URI{scheme: "https", host: "localhost", port: closed_port, path: "/"}

    assert {:error, :fetch_failed} = OAuthHttpClient.get(closed_uri, @loopback, get_opts(cacerts))

    Process.exit(hang, :kill)
    :ok = :ssl.close(hang_listen)
  end

  test "owner death cancels in-flight real TLS metadata IO", %{cacerts: cacerts} = fixture do
    {port, listen} = listen_tls(fixture)

    hang =
      spawn(fn ->
        {:ok, raw} = :ssl.transport_accept(listen)
        {:ok, _tls} = :ssl.handshake(raw, 5_000)
        Process.sleep(60_000)
      end)

    tasks = start_supervised!({Task.Supervisor, name: nil})

    owner =
      Task.Supervisor.async_nolink(tasks, fn ->
        receive do
          :stop -> :ok
        end
      end)

    test = self()
    uri = %URI{scheme: "https", host: "localhost", port: port, path: "/cancel"}

    worker =
      Task.Supervisor.async_nolink(tasks, fn ->
        result =
          DiscoveryIO.run(owner.pid, fn ->
            send(test, {:io, self()})
            OAuthHttpClient.get(uri, @loopback, get_opts(cacerts, request_timeout_ms: 30_000))
          end)

        send(test, {:io_result, result})
      end)

    assert_receive {:io, io}, 5_000
    io_ref = Process.monitor(io)
    Task.shutdown(owner, :brutal_kill)
    assert_receive {:io_result, {:error, :cancelled}}, 5_000
    assert_receive {:DOWN, ^io_ref, :process, ^io, _}, 5_000
    Task.shutdown(worker, :brutal_kill)
    Process.exit(hang, :kill)
    :ok = :ssl.close(listen)
  end

  test "owner death kills hanging DNS work with observed DOWN" do
    test = self()
    tasks = start_supervised!({Task.Supervisor, name: nil})

    owner =
      Task.Supervisor.async_nolink(tasks, fn ->
        receive do
          :stop -> :ok
        end
      end)

    worker =
      Task.Supervisor.async_nolink(tasks, fn ->
        result =
          DiscoveryIO.run(owner.pid, fn ->
            send(test, {:dns_worker, self()})
            Process.sleep(60_000)
            {:ok, [{127, 0, 0, 1}]}
          end)

        send(test, {:dns_result, result})
      end)

    assert_receive {:dns_worker, dns_worker}, 5_000
    dns_ref = Process.monitor(dns_worker)
    Task.shutdown(owner, :brutal_kill)
    assert_receive {:dns_result, {:error, :cancelled}}, 5_000
    assert_receive {:DOWN, ^dns_ref, :process, ^dns_worker, _}, 5_000
    Task.shutdown(worker, :brutal_kill)
  end

  test "fetch DNS timeout through DiscoveryIO binding kills DNS worker with observed DOWN" do
    test = self()

    hanging_resolver = fn _host, _timeout ->
      send(test, {:fetch_dns_worker, self()})
      Process.sleep(60_000)
      {:ok, [{93, 184, 216, 34}]}
    end

    base_opts = [
      dns_resolver: hanging_resolver,
      http_client: fn _uri, _address, _opts -> flunk("HTTP must not run after DNS timeout") end,
      dns_timeout_ms: 50,
      connect_timeout_ms: 50,
      request_timeout_ms: 50
    ]

    wrapped = DiscoveryIO.options(base_opts)

    assert {:error, {:metadata_fetch_error, :dns_timeout}} =
             OAuthHttp.fetch(
               "https://auth.example.test/.well-known/oauth-authorization-server",
               wrapped
             )

    assert_receive {:fetch_dns_worker, dns_worker}, 5_000
    dns_ref = Process.monitor(dns_worker)
    assert_receive {:DOWN, ^dns_ref, :process, ^dns_worker, _}, 5_000
  end

  test "fetch GET timeout through DiscoveryIO binding kills GET worker with observed DOWN" do
    test = self()

    hanging_client = fn _uri, _address, _opts ->
      send(test, {:fetch_get_worker, self()})
      Process.sleep(60_000)
      {:ok, %{status: 200, headers: [], body: "{}"}}
    end

    base_opts = [
      dns_resolver: fn _host, _timeout -> {:ok, [{93, 184, 216, 34}]} end,
      http_client: hanging_client,
      dns_timeout_ms: 1_000,
      connect_timeout_ms: 50,
      request_timeout_ms: 50
    ]

    wrapped = DiscoveryIO.options(base_opts)

    assert {:error, {:metadata_fetch_error, :request_timeout}} =
             OAuthHttp.fetch(
               "https://auth.example.test/.well-known/oauth-authorization-server",
               wrapped
             )

    assert_receive {:fetch_get_worker, get_worker}, 5_000
    get_ref = Process.monitor(get_worker)
    assert_receive {:DOWN, ^get_ref, :process, ^get_worker, _}, 5_000
  end

  test "fetch cancellation through DiscoveryIO binding kills GET worker with observed DOWN" do
    test = self()
    tasks = start_supervised!({Task.Supervisor, name: nil})

    owner =
      Task.Supervisor.async_nolink(tasks, fn ->
        receive do
          {:wrap, base_opts, reply_to} ->
            send(reply_to, {:wrapped, DiscoveryIO.options(base_opts)})

            receive do
              :stop -> :ok
            end
        end
      end)

    hanging_client = fn _uri, _address, _opts ->
      send(test, {:cancel_get_worker, self()})
      Process.sleep(60_000)
      {:ok, %{status: 200, headers: [], body: "{}"}}
    end

    base_opts = [
      dns_resolver: fn _host, _timeout -> {:ok, [{93, 184, 216, 34}]} end,
      http_client: hanging_client,
      dns_timeout_ms: 1_000,
      connect_timeout_ms: 5_000,
      request_timeout_ms: 30_000
    ]

    send(owner.pid, {:wrap, base_opts, test})
    assert_receive {:wrapped, wrapped}, 5_000

    worker =
      Task.Supervisor.async_nolink(tasks, fn ->
        result =
          OAuthHttp.fetch(
            "https://auth.example.test/.well-known/oauth-authorization-server",
            wrapped
          )

        send(test, {:cancel_result, result})
      end)

    assert_receive {:cancel_get_worker, get_worker}, 5_000
    get_ref = Process.monitor(get_worker)
    Task.shutdown(owner, :brutal_kill)
    assert_receive {:cancel_result, {:error, {:metadata_fetch_error, :fetch_failed}}}, 5_000
    assert_receive {:DOWN, ^get_ref, :process, ^get_worker, _}, 5_000
    Task.shutdown(worker, :brutal_kill)
  end

  test "abrupt intermediate death through DiscoveryIO binding kills DNS worker with observed DOWN" do
    test = self()
    tasks = start_supervised!({Task.Supervisor, name: nil})

    hanging_resolver = fn _host, _timeout ->
      send(test, {:abrupt_dns_worker, self()})
      Process.sleep(60_000)
      {:ok, [{93, 184, 216, 34}]}
    end

    base_opts = [
      dns_resolver: hanging_resolver,
      http_client: fn _uri, _address, _opts -> flunk("HTTP must not run") end,
      dns_timeout_ms: 30_000,
      connect_timeout_ms: 5_000,
      request_timeout_ms: 30_000
    ]

    wrapped = DiscoveryIO.options(base_opts)

    worker =
      Task.Supervisor.async_nolink(tasks, fn ->
        OAuthHttp.fetch(
          "https://auth.example.test/.well-known/oauth-authorization-server",
          wrapped
        )
      end)

    assert_receive {:abrupt_dns_worker, dns_worker}, 5_000
    dns_ref = Process.monitor(dns_worker)
    Task.shutdown(worker, :brutal_kill)
    assert_receive {:DOWN, ^dns_ref, :process, ^dns_worker, _}, 5_000
  end

  test "pinned TLS rejects hostname mismatch", %{cacerts: cacerts} = fixture do
    {port, listen} = listen_tls(fixture)

    server =
      spawn(fn ->
        accept_respond(listen, fn _request ->
          {200, [{"content-type", "application/json"}], ~s({"ok":true})}
        end)
      end)

    uri = %URI{scheme: "https", host: "wrong.test", port: port, path: "/metadata"}

    assert {:error, :fetch_failed} =
             OAuthHttpClient.get(uri, @loopback, get_opts(cacerts))

    ref = Process.monitor(server)
    assert_receive {:DOWN, ^ref, :process, ^server, _}, 5_000
  end

  test "credentialed POST rejects hostname mismatch before sending the request", fixture do
    {port, listen} = listen_tls(fixture)
    owner = self()

    {server, monitor} =
      spawn_monitor(fn ->
        accept_respond(listen, fn _ ->
          send(owner, :unexpected_post)
          {200, [], ""}
        end)
      end)

    opts = [
      allowed_private_hosts: ["wrong.test"],
      dns_resolver: fn _, _ -> {:ok, [@loopback]} end,
      cacerts: fixture.cacerts
    ]

    assert {:error, _} =
             OAuthHttp.request(
               :post,
               "https://wrong.test:#{port}/token",
               [{"authorization", "Basic fixture"}],
               "",
               opts
             )

    assert_receive {:DOWN, ^monitor, :process, ^server, _}, 5_000
    refute_received :unexpected_post
  end

  test "bounded trust-store prep fails fast for GET and POST" do
    hanging_loader = fn ->
      Process.sleep(60_000)
      :public_key.cacerts_get()
    end

    get_uri = %URI{scheme: "https", host: "auth.example.test", port: 443, path: "/metadata"}

    started = System.monotonic_time(:millisecond)

    assert {:error, :fetch_failed} =
             OAuthHttpClient.get(
               get_uri,
               {93, 184, 216, 34},
               get_opts([], cacerts_loader: hanging_loader, trust_store_timeout_ms: 100)
               |> Keyword.delete(:cacerts)
             )

    assert System.monotonic_time(:millisecond) - started < 10_000

    started_post = System.monotonic_time(:millisecond)

    assert {:error, {:trust_store_unavailable, {:timeout, 100}}} =
             OAuthHttp.request(
               :post,
               "https://auth.example.test/token",
               [],
               "body",
               dns_resolver: fn _, _ -> {:ok, [{93, 184, 216, 34}]} end,
               request_fun: fn _, _, _, _ -> flunk("transport must not run") end,
               cacerts_loader: hanging_loader,
               trust_store_timeout_ms: 100
             )

    assert System.monotonic_time(:millisecond) - started_post < 10_000
  end

  defp get_opts(cacerts, overrides \\ []) do
    Keyword.merge(
      [
        connect_timeout_ms: 2_000,
        request_timeout_ms: 5_000,
        max_response_bytes: 262_144,
        request_headers: [],
        cacerts: cacerts
      ],
      overrides
    )
  end

  defp listen_tls(%{certfile: certfile, keyfile: keyfile}) do
    {:ok, listen} =
      :ssl.listen(
        0,
        [:binary] ++
          [
            certfile: String.to_charlist(certfile),
            keyfile: String.to_charlist(keyfile),
            verify: :verify_none,
            reuseaddr: true,
            active: false,
            versions: [:"tlsv1.2", :"tlsv1.3"]
          ]
      )

    {:ok, port} = :ssl.sockname(listen) |> then(fn {:ok, {_, port}} -> {:ok, port} end)
    {port, listen}
  end

  defp accept_respond(listen, responder) do
    result =
      with {:ok, raw} <- :ssl.transport_accept(listen, 10_000),
           {:ok, socket} <- :ssl.handshake(raw, 5_000) do
        try do
          request = read_tls_request(socket, "")
          {status, headers, body} = responder.(request)
          reason = if status == 200, do: "OK", else: "Result"

          :ssl.send(
            socket,
            "HTTP/1.1 #{status} #{reason}\r\n" <>
              "Content-Length: #{byte_size(body)}\r\n" <>
              Enum.map_join(headers, "", fn {name, value} -> "#{name}: #{value}\r\n" end) <>
              "\r\n" <> body
          )
        after
          :ssl.close(socket)
        end
      else
        _ -> :ok
      end

    :ssl.close(listen)
    result
  end

  defp read_tls_request(socket, buffer) do
    case String.split(buffer, "\r\n\r\n", parts: 2) do
      [head, rest] ->
        [request_line | header_lines] = String.split(head, "\r\n")
        [method, target | _] = String.split(request_line, " ")
        headers = parse_headers(header_lines)
        length = content_length(headers)
        body = read_tls_body(socket, rest, length)
        %{method: method, target: target, headers: headers, body: body}

      [_incomplete] ->
        {:ok, next} = :ssl.recv(socket, 0, 5_000)
        read_tls_request(socket, buffer <> next)
    end
  end

  defp parse_headers(lines) do
    Enum.map(lines, fn line ->
      [name | value] = String.split(line, ":", parts: 2)
      {String.downcase(String.trim(name)), String.trim(Enum.join(value, ":"))}
    end)
  end

  defp content_length(headers) do
    case List.keyfind(headers, "content-length", 0) do
      {_, value} -> String.to_integer(String.trim(value))
      nil -> 0
    end
  end

  defp read_tls_body(_socket, rest, 0), do: rest

  defp read_tls_body(_socket, rest, length) when byte_size(rest) >= length,
    do: binary_part(rest, 0, length)

  defp read_tls_body(socket, rest, length) do
    {:ok, next} = :ssl.recv(socket, 0, 5_000)
    read_tls_body(socket, rest <> next, length)
  end
end
