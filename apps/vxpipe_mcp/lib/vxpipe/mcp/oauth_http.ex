defmodule Vxpipe.MCP.OAuthHttp do
  @moduledoc """
  Owned pinned OAuth HTTP boundary: metadata GET with bounded redirects and
  protocol POST without redirects.

  The fetch boundary and the pinned protocol boundary are adapted from ExMCP's
  metadata fetcher and hardened HTTP client (MIT, Copyright (c) 2025 ExMCP
  Contributors); see NOTICE.
  """

  alias Vxpipe.MCP.{OAuthDns, OAuthHttpClient, OAuthTrustStore}

  @redirect_statuses [301, 302, 303, 307, 308]
  @fetch_headers [
    {"accept", "application/json"},
    {"accept-encoding", "identity"},
    {"user-agent", "vxpipe-mcp-oauth"}
  ]

  def fetch(url, opts \\ [])

  def fetch(url, opts) when is_binary(url) and is_list(opts) do
    opts = fetch_options(opts)

    with :ok <- validate_fetch_options(opts),
         {:ok, uri} <- parse_uri(url) do
      fetch_redirects(uri, opts, 0, [], 0)
    else
      {:error, {:metadata_fetch_error, _}} = error -> error
      _ -> {:error, {:metadata_fetch_error, :invalid_uri}}
    end
  end

  def fetch(_url, _opts), do: {:error, {:metadata_fetch_error, :invalid_uri}}

  def request(method, url, headers \\ [], body \\ nil, opts \\ [])

  def request(method, url, headers, body, opts)
      when method in [:get, :post, :put, :delete] and is_binary(url) and is_list(headers) and
             is_list(opts) do
    opts = request_options(opts)

    with :ok <- validate_request_options(opts),
         {:ok, uri, address} <- resolve_target(url, opts),
         {:ok, body} <- normalize_body(body, opts),
         {:ok, request} <- build_request(method, uri, address, headers, body),
         :ok <- ensure_ssl_started(),
         result <- perform(method, request, uri, address, opts) do
      normalize_protocol_response(result, opts)
    end
  end

  def request(_method, _url, _headers, _body, _opts), do: {:error, :invalid_request}

  def resolve_target(url, opts \\ [])

  def resolve_target(url, opts) when is_binary(url) and is_list(opts) do
    opts = request_options(opts)

    with :ok <- validate_request_options(opts),
         {:ok, uri} <- parse_uri(url),
         :ok <- validate_protocol_uri(uri, opts),
         {:ok, addresses} <- resolve_addresses(uri.host, opts),
         :ok <- validate_protocol_addresses(uri, addresses, opts) do
      {:ok, uri, addresses |> Enum.sort() |> hd()}
    end
  end

  def options(overrides) when is_list(overrides), do: request_options(overrides)

  defp fetch_options(opts) do
    opts
    |> Keyword.take([
      :max_redirects,
      :max_response_bytes,
      :max_aggregate_bytes,
      :dns_timeout_ms,
      :connect_timeout_ms,
      :request_timeout_ms,
      :allowed_redirect_origins,
      :allow_insecure_loopback,
      :dns_resolver,
      :http_client,
      :cacerts,
      :cacerts_loader,
      :trust_store_timeout_ms
    ])
    |> Keyword.merge(
      max_redirects: 3,
      max_response_bytes: 262_144,
      max_aggregate_bytes: 524_288,
      dns_timeout_ms: 1_000,
      connect_timeout_ms: 2_000,
      request_timeout_ms: 5_000,
      allowed_redirect_origins: [],
      allow_insecure_loopback: false,
      dns_resolver: OAuthDns,
      http_client: OAuthHttpClient
    )
    |> Keyword.merge(
      Keyword.take(opts, [
        :max_redirects,
        :max_response_bytes,
        :max_aggregate_bytes,
        :dns_timeout_ms,
        :connect_timeout_ms,
        :request_timeout_ms,
        :allowed_redirect_origins,
        :allow_insecure_loopback,
        :dns_resolver,
        :http_client,
        :cacerts,
        :cacerts_loader,
        :trust_store_timeout_ms
      ])
    )
    |> Keyword.put(:request_headers, @fetch_headers)
  end

  defp request_options(opts) do
    defaults = [
      dns_timeout_ms: 1_000,
      connect_timeout_ms: 2_000,
      request_timeout_ms: 5_000,
      max_request_bytes: 1_048_576,
      max_response_bytes: 1_048_576,
      max_header_bytes: 65_536,
      allow_insecure_loopback: true,
      allowed_private_hosts: [],
      dns_resolver: OAuthDns
    ]

    defaults
    |> Keyword.merge(
      Keyword.take(opts, [
        :dns_timeout_ms,
        :connect_timeout_ms,
        :request_timeout_ms,
        :max_request_bytes,
        :max_response_bytes,
        :max_header_bytes,
        :allow_insecure_loopback,
        :allowed_private_hosts,
        :dns_resolver,
        :cacerts,
        :cacerts_loader,
        :trust_store_timeout_ms,
        :request_fun,
        :ssl_options
      ])
    )
  end

  defp fetch_redirects(uri, opts, count, visited, aggregate) do
    with :ok <- validate_fetch_uri(uri, opts),
         canonical = canonical_uri(uri),
         :ok <- check_count(count, opts),
         :ok <- check_cycle(canonical, visited),
         {:ok, address} <- validate_fetch_target(uri, opts),
         {:ok, response} <- fetch_one(uri, address, opts),
         :ok <- validate_fetch_response(response, opts),
         {:ok, next_aggregate} <- add_bytes(aggregate, byte_size(response.body), opts) do
      if response.status in @redirect_statuses do
        with {:ok, redirected} <- redirect_uri(uri, response.headers, opts),
             :ok <- validate_redirect_origin(uri, redirected, opts) do
          fetch_redirects(redirected, opts, count + 1, [canonical | visited], next_aggregate)
        end
      else
        {:ok, Map.put(response, :final_url, to_string(uri))}
      end
    end
  end

  defp validate_fetch_target(uri, opts) do
    with :ok <- validate_fetch_uri(uri, opts),
         {:ok, addresses} <- resolve_addresses(uri.host, opts),
         :ok <- validate_fetch_addresses(addresses, uri, opts) do
      {:ok, addresses |> Enum.sort() |> hd()}
    end
  end

  defp parse_uri(url) do
    case URI.new(url) do
      {:ok, %URI{} = uri} -> {:ok, uri}
      {:error, _} -> {:error, :invalid_uri}
    end
  end

  defp validate_fetch_uri(%URI{} = uri, opts) do
    cond do
      uri.scheme != "https" and not insecure_loopback?(uri, opts) ->
        err(:https_required)

      not is_nil(uri.userinfo) ->
        err(:userinfo_forbidden)

      not is_nil(uri.fragment) ->
        err(:fragment_forbidden)

      not is_binary(uri.host) or not valid_host?(uri.host) ->
        err(:invalid_uri)

      uri.port && uri.port not in 1..65_535 ->
        err(:invalid_uri)

      true ->
        :ok
    end
  end

  defp validate_protocol_uri(%URI{} = uri, opts) do
    cond do
      not is_binary(uri.host) or not valid_host?(uri.host) ->
        {:error, :invalid_uri}

      uri.scheme == "https" ->
        validate_uri_components(uri)

      uri.scheme == "http" and opts[:allow_insecure_loopback] == true and
          literal_loopback?(uri.host) ->
        validate_uri_components(uri)

      uri.scheme == "http" ->
        {:error, :https_required}

      true ->
        {:error, :https_required}
    end
  end

  defp validate_uri_components(uri) do
    cond do
      not is_nil(uri.userinfo) -> {:error, :userinfo_forbidden}
      not is_nil(uri.fragment) -> {:error, :fragment_forbidden}
      uri.port && uri.port not in 1..65_535 -> {:error, :invalid_uri}
      true -> :ok
    end
  end

  defp resolve_addresses(host, opts) do
    resolver = opts[:dns_resolver]

    result =
      run_bounded(
        fn ->
          cond do
            is_function(resolver, 2) -> resolver.(host, opts[:dns_timeout_ms])
            is_atom(resolver) -> resolver.resolve(host, opts[:dns_timeout_ms])
            true -> {:error, :dns_failed}
          end
        end,
        opts[:dns_timeout_ms],
        {:error, :dns_timeout}
      )

    case result do
      {:ok, addresses} when is_list(addresses) and addresses != [] ->
        {:ok, Enum.uniq(addresses)}

      {:error, :dns_timeout} ->
        timeout_or_fetch_error(opts)

      _ ->
        dns_failed(opts)
    end
  rescue
    _ -> dns_failed(opts)
  end

  defp timeout_or_fetch_error(opts) do
    if Keyword.has_key?(opts, :max_redirects),
      do: {:error, {:metadata_fetch_error, :dns_timeout}},
      else: {:error, :dns_timeout}
  end

  defp dns_failed(opts) do
    if Keyword.has_key?(opts, :max_redirects),
      do: {:error, {:metadata_fetch_error, :dns_failed}},
      else: {:error, :dns_failed}
  end

  defp validate_fetch_addresses(addresses, uri, opts) do
    valid? =
      if insecure_loopback?(uri, opts),
        do: Enum.all?(addresses, &OAuthDns.loopback_address?/1),
        else: Enum.all?(addresses, &OAuthDns.public_address?/1)

    if valid?, do: :ok, else: {:error, {:metadata_fetch_error, :non_public_address}}
  end

  defp validate_protocol_addresses(uri, addresses, opts) do
    normalized = String.downcase(uri.host)
    allowed? = normalized in Enum.map(opts[:allowed_private_hosts], &String.downcase/1)

    cond do
      Enum.all?(addresses, &OAuthDns.public_address?/1) -> :ok
      loopback_uri?(uri, opts) and Enum.all?(addresses, &OAuthDns.loopback_address?/1) -> :ok
      uri.scheme == "https" and allowed? -> :ok
      true -> {:error, :non_public_address}
    end
  end

  defp fetch_one(uri, address, opts) do
    client = opts[:http_client]
    timeout = opts[:connect_timeout_ms] + opts[:request_timeout_ms]

    result =
      run_bounded(
        fn ->
          cond do
            is_function(client, 3) -> client.(uri, address, opts)
            is_atom(client) -> client.get(uri, address, opts)
            true -> {:error, :fetch_failed}
          end
        end,
        timeout,
        {:error, :request_timeout}
      )

    case result do
      {:ok, %{status: status, headers: headers, body: body}}
      when is_integer(status) and is_list(headers) and is_binary(body) ->
        {:ok, %{status: status, headers: normalize_headers(headers), body: body}}

      {:error, :response_too_large} ->
        {:error, {:metadata_fetch_error, :response_too_large}}

      {:error, :request_timeout} ->
        {:error, {:metadata_fetch_error, :request_timeout}}

      _ ->
        {:error, {:metadata_fetch_error, :fetch_failed}}
    end
  rescue
    _ -> {:error, {:metadata_fetch_error, :fetch_failed}}
  end

  defp validate_fetch_response(response, opts) do
    cond do
      compressed?(response.headers) ->
        {:error, {:metadata_fetch_error, :compressed_response}}

      byte_size(response.body) > opts[:max_response_bytes] ->
        {:error, {:metadata_fetch_error, :response_too_large}}

      true ->
        :ok
    end
  end

  defp redirect_uri(base, headers, opts) do
    case header_values(headers, "location") do
      [location] ->
        redirected = URI.merge(base, location)

        with :ok <- validate_redirect_target(redirected, opts) do
          {:ok, redirected}
        end

      [] ->
        {:error, {:metadata_fetch_error, :missing_redirect_location}}

      _multiple ->
        {:error, {:metadata_fetch_error, :invalid_redirect}}
    end
  rescue
    _ -> {:error, {:metadata_fetch_error, :invalid_redirect}}
  end

  defp validate_redirect_target(uri, opts) do
    case validate_fetch_uri(uri, opts) do
      :ok -> :ok
      {:error, {_, reason}} -> {:error, {:metadata_fetch_error, reason}}
      {:error, reason} -> {:error, {:metadata_fetch_error, reason}}
    end
  end

  defp validate_redirect_origin(source, target, opts) do
    target_origin = origin(target)

    if target_origin == origin(source) or target_origin in opts[:allowed_redirect_origins],
      do: :ok,
      else: {:error, {:metadata_fetch_error, :cross_origin_redirect}}
  end

  defp insecure_loopback?(%URI{scheme: "http", host: host}, opts) do
    opts[:allow_insecure_loopback] == true and host in ["localhost", "127.0.0.1", "::1"]
  end

  defp insecure_loopback?(_uri, _opts), do: false

  defp loopback_uri?(uri, opts),
    do: opts[:allow_insecure_loopback] == true and literal_loopback?(uri.host)

  defp literal_loopback?(host), do: String.downcase(host) in ["localhost", "127.0.0.1", "::1"]

  defp check_count(count, opts) do
    if count <= opts[:max_redirects],
      do: :ok,
      else: {:error, {:metadata_fetch_error, :redirect_limit}}
  end

  defp check_cycle(canonical, visited) do
    if canonical in visited,
      do: {:error, {:metadata_fetch_error, :redirect_cycle}},
      else: :ok
  end

  defp add_bytes(current, additional, opts) do
    total = current + additional

    if total <= opts[:max_aggregate_bytes],
      do: {:ok, total},
      else: {:error, {:metadata_fetch_error, :aggregate_response_too_large}}
  end

  defp validate_fetch_options(opts) do
    with :ok <-
           validate_integers(opts, [
             :max_redirects,
             :max_response_bytes,
             :max_aggregate_bytes,
             :dns_timeout_ms,
             :connect_timeout_ms,
             :request_timeout_ms
           ]),
         :ok <- validate_bool(opts[:allow_insecure_loopback]),
         :ok <- validate_origins(opts[:allowed_redirect_origins]),
         :ok <- validate_cacerts(opts[:cacerts]),
         :ok <- validate_trust_store_opts(opts),
         :ok <- validate_callback(opts[:dns_resolver], :resolve, 2) do
      validate_callback(opts[:http_client], :get, 3)
    end
  end

  defp validate_integers(opts, keys) do
    if Enum.all?(keys, &(is_integer(opts[&1]) and opts[&1] >= 0)),
      do: :ok,
      else: {:error, {:metadata_fetch_error, :invalid_options}}
  end

  defp validate_bool(value) when is_boolean(value), do: :ok
  defp validate_bool(_), do: {:error, {:metadata_fetch_error, :invalid_options}}

  defp validate_origins(origins) when is_list(origins) do
    if Enum.all?(origins, &valid_origin?/1),
      do: :ok,
      else: {:error, {:metadata_fetch_error, :invalid_options}}
  end

  defp validate_origins(_), do: {:error, {:metadata_fetch_error, :invalid_options}}

  defp validate_cacerts(nil), do: :ok

  defp validate_cacerts(certs) when is_list(certs) and certs != [] do
    if Enum.all?(certs, &(is_binary(&1) or match?({:cert, _, _}, &1))),
      do: :ok,
      else: {:error, {:metadata_fetch_error, :invalid_options}}
  end

  defp validate_cacerts(_), do: {:error, {:metadata_fetch_error, :invalid_options}}

  defp validate_trust_store_opts(opts) do
    loader_valid? =
      is_nil(opts[:cacerts_loader]) or is_function(opts[:cacerts_loader], 0)

    timeout_valid? =
      is_nil(opts[:trust_store_timeout_ms]) or
        (is_integer(opts[:trust_store_timeout_ms]) and opts[:trust_store_timeout_ms] > 0)

    if loader_valid? and timeout_valid?,
      do: :ok,
      else: {:error, {:metadata_fetch_error, :invalid_options}}
  end

  defp valid_origin?(value) when is_binary(value) do
    case parse_uri(value) do
      {:ok, uri} -> validate_fetch_uri(uri, fetch_options([])) == :ok and value == origin(uri)
      _ -> false
    end
  end

  defp valid_origin?(_), do: false

  defp validate_callback(callback, _fun, arity) when is_function(callback, arity), do: :ok

  defp validate_callback(module, function, arity) when is_atom(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, function, arity),
      do: :ok,
      else: {:error, {:metadata_fetch_error, :invalid_options}}
  end

  defp validate_callback(_, _, _), do: {:error, {:metadata_fetch_error, :invalid_options}}

  defp normalize_body(nil, _opts), do: {:ok, ""}

  defp normalize_body(body, opts) do
    body = IO.iodata_to_binary(body)

    if byte_size(body) <= opts[:max_request_bytes],
      do: {:ok, body},
      else: {:error, :request_too_large}
  rescue
    _ -> {:error, :invalid_request_body}
  end

  defp build_request(method, uri, address, headers, body) do
    with {:ok, normalized} <- normalize_headers_strict(headers) do
      headers =
        normalized
        |> delete_header("host")
        |> delete_header("accept-encoding")
        |> List.insert_at(0, {"host", authority(uri)})
        |> List.insert_at(1, {"accept-encoding", "identity"})
        |> Enum.map(fn {k, v} -> {String.to_charlist(k), String.to_charlist(v)} end)

      pinned =
        uri
        |> Map.put(:host, address |> :inet.ntoa() |> to_string())
        |> URI.to_string()
        |> to_charlist()

      case method do
        m when m in [:get, :delete] ->
          {:ok, {pinned, headers}}

        m when m in [:post, :put] ->
          content_type = header_value(normalized, "content-type") || "application/octet-stream"
          {:ok, {pinned, headers, to_charlist(content_type), body}}
      end
    end
  end

  defp normalize_headers_strict(headers) do
    Enum.reduce_while(headers, {:ok, []}, fn
      {name, value}, {:ok, acc} ->
        name = to_string(name)
        value = to_string(value)

        if name != "" and not String.contains?(name, ["\r", "\n", ":"]) and
             not String.contains?(value, ["\r", "\n"]) do
          {:cont, {:ok, [{String.downcase(name), value} | acc]}}
        else
          {:halt, {:error, :invalid_header}}
        end

      _other, _acc ->
        {:halt, {:error, :invalid_header}}
    end)
    |> case do
      {:ok, normalized} -> {:ok, Enum.reverse(normalized)}
      error -> error
    end
  end

  defp perform(method, request, uri, address, opts) do
    with {:ok, ssl} <- ssl_options(uri, opts) do
      http_options = [
        timeout: opts[:request_timeout_ms],
        connect_timeout: opts[:connect_timeout_ms],
        autoredirect: false,
        ssl: ssl
      ]

      request_options = [body_format: :binary]

      case opts[:request_fun] do
        fun when is_function(fun, 4) -> fun.(method, request, http_options, request_options)
        nil -> OAuthHttpClient.protocol_request(method, uri, address, request, http_options, opts)
      end
    end
  rescue
    _ -> {:error, :request_failed}
  catch
    _, _ -> {:error, :request_failed}
  end

  defp ssl_options(%URI{scheme: "https", host: host}, opts) do
    overrides =
      (opts[:ssl_options] || [])
      |> Keyword.drop([
        :verify,
        :server_name_indication,
        :customize_hostname_check,
        :verify_fun,
        :partial_chain,
        :versions,
        :cacerts,
        :cacertfile
      ])

    with {:ok, cacerts} <- OAuthTrustStore.get(opts) do
      defaults = [
        verify: :verify_peer,
        cacerts: cacerts,
        versions: [:"tlsv1.2", :"tlsv1.3"],
        server_name_indication: String.to_charlist(host),
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]

      {:ok, Keyword.merge(defaults, overrides)}
    end
  end

  defp ssl_options(_uri, _opts), do: {:ok, []}

  defp normalize_protocol_response({:ok, {{_v, status, _r}, headers, body}}, opts)
       when is_integer(status) and is_list(headers) do
    body = IO.iodata_to_binary(body)

    cond do
      compressed?(headers) -> {:error, :compressed_response}
      too_large?(headers, body, opts[:max_response_bytes]) -> {:error, :response_too_large}
      true -> {:ok, {{~c"HTTP/1.1", status, ~c"Result"}, headers, body}}
    end
  rescue
    _ -> {:error, :invalid_response}
  end

  defp normalize_protocol_response({:error, _} = error, _opts), do: error
  defp normalize_protocol_response(_other, _opts), do: {:error, :invalid_response}

  defp too_large?(headers, body, max) do
    byte_size(body) > max or
      Enum.any?(headers, fn {name, value} ->
        if String.downcase(to_string(name)) == "content-length" do
          case Integer.parse(to_string(value)) do
            {length, ""} -> length > max
            _ -> true
          end
        else
          false
        end
      end)
  end

  defp compressed?(headers) do
    Enum.any?(headers, fn {name, value} ->
      String.downcase(to_string(name)) == "content-encoding" and
        String.downcase(String.trim(to_string(value))) not in ["", "identity"]
    end)
  end

  defp authority(uri) do
    host = if String.contains?(uri.host, ":"), do: "[#{uri.host}]", else: uri.host
    default = if uri.scheme == "https", do: 443, else: 80
    if uri.port && uri.port != default, do: "#{host}:#{uri.port}", else: host
  end

  defp delete_header(headers, name), do: Enum.reject(headers, fn {k, _} -> k == name end)

  defp header_value(headers, name) do
    Enum.find_value(headers, fn {k, v} -> if k == name, do: v end)
  end

  defp validate_request_options(opts) do
    keys = [
      :dns_timeout_ms,
      :connect_timeout_ms,
      :request_timeout_ms,
      :max_request_bytes,
      :max_response_bytes,
      :max_header_bytes
    ]

    valid? =
      Enum.all?(keys, &(is_integer(opts[&1]) and opts[&1] > 0)) and
        is_boolean(opts[:allow_insecure_loopback]) and
        is_list(opts[:allowed_private_hosts]) and
        Enum.all?(opts[:allowed_private_hosts], &is_binary/1) and
        valid_resolver?(opts[:dns_resolver]) and
        valid_fun?(opts[:request_fun], 4) and
        valid_ssl?(opts[:ssl_options]) and
        valid_trust_loader?(opts[:cacerts_loader]) and
        valid_trust_timeout?(opts[:trust_store_timeout_ms])

    if valid?, do: :ok, else: {:error, :invalid_options}
  end

  defp valid_resolver?(r) when is_function(r, 2), do: true

  defp valid_resolver?(r) when is_atom(r),
    do: Code.ensure_loaded?(r) and function_exported?(r, :resolve, 2)

  defp valid_resolver?(_), do: false

  defp valid_fun?(nil, _), do: true
  defp valid_fun?(fun, arity), do: is_function(fun, arity)

  defp valid_ssl?(nil), do: true
  defp valid_ssl?(value), do: Keyword.keyword?(value)

  defp valid_trust_loader?(nil), do: true
  defp valid_trust_loader?(fun), do: is_function(fun, 0)

  defp valid_trust_timeout?(nil), do: true
  defp valid_trust_timeout?(timeout), do: is_integer(timeout) and timeout > 0

  defp valid_host?(host),
    do: byte_size(host) <= 253 and String.match?(host, ~r/^[A-Za-z0-9.:-]+$/)

  defp ensure_ssl_started do
    case Application.ensure_all_started(:ssl) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, {:ssl_start_failed, reason}}
    end
  end

  defp run_bounded(fun, timeout, timeout_result) do
    owner = self()
    ref = make_ref()

    pid =
      spawn_link(fn ->
        result =
          try do
            fun.()
          rescue
            _ -> {:error, :worker_failed}
          catch
            _, _ -> {:error, :worker_failed}
          end

        send(owner, {ref, result})
      end)

    monitor = Process.monitor(pid)

    receive do
      {^ref, result} ->
        Process.demonitor(monitor, [:flush])
        result

      {:DOWN, ^monitor, :process, ^pid, _} ->
        {:error, :worker_failed}
    after
      timeout ->
        Process.unlink(pid)
        Process.exit(pid, :kill)
        await_down(monitor, pid)
        timeout_result
    end
  end

  defp await_down(monitor, pid) do
    receive do
      {:DOWN, ^monitor, :process, ^pid, _} -> :ok
    after
      5_000 -> Process.demonitor(monitor, [:flush])
    end
  end

  defp normalize_headers(headers) do
    Enum.map(headers, fn {k, v} -> {String.downcase(to_string(k)), to_string(v)} end)
  end

  defp header_values(headers, name) do
    for {^name, value} <- headers, do: String.trim(value)
  end

  defp canonical_uri(uri) do
    uri
    |> Map.put(:scheme, String.downcase(uri.scheme))
    |> Map.put(:host, uri.host |> String.downcase() |> String.trim_trailing("."))
    |> Map.put(:port, canonical_port(uri))
    |> Map.put(:path, uri.path || "/")
    |> Map.put(:fragment, nil)
    |> to_string()
  end

  defp canonical_port(%URI{scheme: "https", port: 443}), do: nil
  defp canonical_port(uri), do: uri.port

  defp origin(uri) do
    host = uri.host |> String.downcase() |> String.trim_trailing(".")
    port = uri.port || 443
    host = if String.contains?(host, ":"), do: "[#{host}]", else: host
    if port == 443, do: "https://#{host}", else: "https://#{host}:#{port}"
  end

  defp err(reason), do: {:error, {:metadata_fetch_error, reason}}
end
