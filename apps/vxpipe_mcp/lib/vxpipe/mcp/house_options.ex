defmodule Vxpipe.MCP.HouseOptions do
  @moduledoc false

  @protocol_version "2025-11-25"

  @spec build(keyword()) ::
          {:ok,
           %{
             endpoint: String.t(),
             connect: keyword(),
             integration: pid() | nil,
             use_sse: boolean()
           }}
          | {:error, term()}
  def build(opts) when is_list(opts) do
    with {:ok, endpoint} <- fetch_endpoint(opts),
         :ok <- validate_endpoint(endpoint, opts),
         {:ok, timeouts} <- timeouts(opts),
         {:ok, limits} <- limits(opts, timeouts),
         {:ok, network_policy} <- network_policy(endpoint, opts),
         {:ok, static_headers} <- static_headers(opts),
         {:ok, admission} <- admission(opts),
         {:ok, use_sse} <- use_sse(opts) do
      {auth_provider, provider_state} =
        case Keyword.get(opts, :auth_provider) do
          {provider, state} -> {provider, state}
          nil -> {nil, nil}
        end

      request_headers =
        if auth_provider, do: fn _context -> request_headers(auth_provider, provider_state) end

      cleanup = fn context, stage ->
        cleanup_headers(admission, auth_provider, provider_state, static_headers, context, stage)
      end

      prepare_request = fn
        %{purpose: :cleanup} = context ->
          case cleanup.(context, :prepare) do
            {:ok, _headers} -> :ok
            {:error, {:cleanup_denied, reason}} -> {:error, reason}
            {:error, reason} when is_atom(reason) -> {:error, reason}
          end

        context ->
          admit_request(admission, context, :prepare)
      end

      admit = fn context ->
        with :ok <- authorize_effective(auth_provider, provider_state),
             do: admit_request(admission, context, :submit)
      end

      connect =
        [
          protocol_version: @protocol_version,
          request_headers_phase: :before_dns,
          prepare_request: prepare_request,
          timeout: timeouts.request_timeout,
          limits: limits,
          header_max_bytes: 266_368
        ]
        |> maybe_put(:headers, static_headers, static_headers != [])
        |> maybe_put(:request_headers, request_headers, not is_nil(request_headers))
        |> Keyword.put(:cleanup_headers, fn context -> cleanup.(context, :submit) end)
        |> Keyword.put(:admit, admit)
        |> with_network_policy(network_policy)

      {:ok,
       %{
         endpoint: endpoint,
         connect: connect,
         integration: integration_pid(opts),
         use_sse: use_sse
       }}
    end
  end

  defp use_sse(opts) do
    case Keyword.get(opts, :use_sse, true) do
      true -> {:ok, true}
      false -> {:ok, false}
      _ -> {:error, {:invalid_limit, :use_sse}}
    end
  end

  defp fetch_endpoint(opts) do
    case Keyword.fetch(opts, :url) do
      {:ok, endpoint} when is_binary(endpoint) -> {:ok, endpoint}
      :error -> Keyword.fetch(opts, :endpoint)
    end
    |> case do
      {:ok, endpoint} when is_binary(endpoint) -> {:ok, endpoint}
      _ -> {:error, :invalid_endpoint}
    end
  end

  defp validate_endpoint(endpoint, _opts) do
    case URI.new(endpoint) do
      {:ok, %URI{scheme: "http", host: host}} when is_binary(host) ->
        if loopback_host?(host), do: :ok, else: {:error, :invalid_endpoint}

      {:ok, %URI{scheme: "https", host: host}} when is_binary(host) and host != "" ->
        if loopback_host?(host), do: {:error, :invalid_endpoint}, else: :ok

      _ ->
        {:error, :invalid_endpoint}
    end
  end

  defp loopback_host?(host) do
    normalized = String.downcase(host)

    case :inet.parse_address(String.to_charlist(normalized)) do
      {:ok, {127, _b, _c, _d}} -> true
      {:ok, {0, 0, 0, 0, 0, 0, 0, 1}} -> true
      _other -> normalized == "localhost"
    end
  end

  defp timeouts(opts) do
    request_timeout =
      Keyword.get(opts, :request_timeout, Keyword.get(opts, :request_timeout_ms, 30_000))

    connect_timeout =
      Keyword.get(
        opts,
        :connect_timeout,
        Keyword.get(opts, :timeout, Keyword.get(opts, :connect_timeout_ms, 5_000))
      )

    handshake_timeout =
      Keyword.get(
        opts,
        :stream_handshake_timeout,
        Keyword.get(opts, :stream_handshake_timeout_ms, 15_000)
      )

    idle_timeout =
      Keyword.get(opts, :stream_idle_timeout, Keyword.get(opts, :stream_idle_timeout_ms, 60_000))

    dns_timeout =
      Keyword.get(opts, :dns_timeout, Keyword.get(opts, :dns_timeout_ms, 1_000))

    timeouts = [request_timeout, connect_timeout, handshake_timeout, idle_timeout, dns_timeout]

    if Enum.all?(timeouts, &(is_integer(&1) and &1 > 0)) do
      {:ok,
       %{
         request_timeout: request_timeout,
         connect_timeout: connect_timeout,
         handshake_timeout: handshake_timeout,
         dns_timeout: dns_timeout,
         setup_timeout: max(connect_timeout, handshake_timeout),
         idle_timeout: idle_timeout
       }}
    else
      {:error, {:invalid_limit, :timeout}}
    end
  end

  defp limits(opts, timeouts) do
    request_bytes = Keyword.get(opts, :max_request_bytes, 262_144)
    response_bytes = Keyword.get(opts, :max_response_bytes, 262_144)
    frame_bytes = Keyword.get(opts, :max_stream_buffer_bytes, 262_144)

    if Enum.all?([request_bytes, response_bytes, frame_bytes], &(is_integer(&1) and &1 > 0)) do
      {:ok,
       [
         request_bytes: request_bytes,
         response_bytes: response_bytes,
         sse_frame_bytes: frame_bytes,
         sse_stream_bytes: response_bytes,
         setup_timeout: timeouts.setup_timeout,
         cleanup_timeout: min(timeouts.request_timeout, 5_000),
         dns_timeout: timeouts.dns_timeout,
         connect_timeout: timeouts.connect_timeout,
         stream_handshake_timeout: timeouts.handshake_timeout,
         stream_idle_timeout: timeouts.idle_timeout
       ]}
    else
      {:error, {:invalid_limit, :max_response_bytes}}
    end
  end

  defp network_policy(endpoint, opts) do
    %URI{scheme: scheme, host: host} = URI.parse(endpoint)
    allowed = Keyword.get(opts, :allowed_private_hosts, [])
    resolver = dns_resolver(opts)

    cond do
      scheme == "http" ->
        base = [allow_loopback_http: true]
        {:ok, maybe_put_resolver(base, resolver)}

      scheme == "https" ->
        allowed_down = allowed |> List.wrap() |> Enum.map(&String.downcase(to_string(&1), :ascii))
        host_down = String.downcase(host || "", :ascii)

        allow_address = fn _target, address ->
          host_down in allowed_down or McpHouse.Client.NetworkPolicy.public_address?(address)
        end

        base = [allow_address: allow_address]
        {:ok, maybe_put_resolver(base, resolver)}

      true ->
        {:error, :invalid_endpoint}
    end
  end

  defp static_headers(opts) do
    case Keyword.get(opts, :headers, []) do
      headers when is_list(headers) -> {:ok, headers}
      _ -> {:error, :invalid_authentication}
    end
  end

  defp admission(opts) do
    case Keyword.fetch(opts, :submission_admission) do
      {:ok, admission} when is_function(admission, 3) -> {:ok, admission}
      :error -> {:ok, nil}
      _ -> {:error, :invalid_authentication}
    end
  end

  defp with_network_policy(connect, nil), do: connect
  defp with_network_policy(connect, policy), do: Keyword.put(connect, :network_policy, policy)

  defp maybe_put(connect, _key, _value, false), do: connect
  defp maybe_put(connect, key, value, true), do: Keyword.put(connect, key, value)

  defp request_headers(provider, state) do
    try do
      case provider.get_headers(state) do
        {:ok, headers, _state} when is_list(headers) -> {:ok, headers}
        _ -> {:error, :mcp_credentials_unavailable}
      end
    catch
      :exit, :mcp_credentials_unavailable -> {:error, :mcp_credentials_unavailable}
      _, _ -> {:error, :mcp_credentials_unavailable}
    end
  end

  # MCP House classifies cancellation as cleanup. It is an ordinary authorized
  # POST on a live session. Only DELETE can use a retirement permission.
  defp cleanup_headers(
         admission,
         provider,
         state,
         static,
         %{http_method: "POST", rpc_method: "notifications/cancelled"} = context,
         stage
       ) do
    with nil <- cleanup_permission(context),
         :ok <- admit_request(admission, context, :prepare),
         {:ok, provided} <- if(provider, do: request_headers(provider, state), else: {:ok, []}),
         :ok <- authorize_effective_stage(stage, provider, state),
         :ok <- authorize_submission(stage, fn -> admit_request(admission, context, :submit) end) do
      {:ok, static ++ provided}
    else
      {:error, _reason} = error -> error
      _permission -> {:error, {:cleanup_denied, :session_retired}}
    end
  end

  defp cleanup_headers(admission, provider, state, static, %{http_method: "DELETE"} = ctx, stage) do
    permission = cleanup_permission(ctx)

    with :ok <- admit_cleanup(admission, :prepare, permission),
         {:ok, headers} <-
           if(provider, do: fetch_cleanup_headers(provider, state), else: {:ok, static}),
         :ok <- authorize_effective_stage(stage, provider, state),
         :ok <-
           authorize_submission(stage, fn -> admit_cleanup(admission, :submit, permission) end) do
      {:ok, headers}
    end
  end

  defp cleanup_headers(_admission, _provider, _state, _static, _context, _stage),
    do: {:error, {:cleanup_denied, :session_retired}}

  defp authorize_submission(:prepare, _submit), do: :ok
  defp authorize_submission(:submit, submit), do: submit.()

  defp authorize_effective_stage(:prepare, _provider, _state), do: :ok

  defp authorize_effective_stage(:submit, provider, state),
    do: authorize_effective(provider, state)

  defp authorize_effective(nil, _state), do: :ok

  defp authorize_effective(provider, state) do
    cond do
      function_exported?(provider, :authorize_submission, 1) ->
        try do
          case provider.authorize_submission(state) do
            :ok -> :ok
            {:error, _reason} -> {:error, :session_retired}
            _ -> {:error, :session_retired}
          end
        rescue
          _ -> {:error, :session_retired}
        catch
          _, _ -> {:error, :session_retired}
        end

      true ->
        :ok
    end
  end

  defp fetch_cleanup_headers(provider, state) do
    try do
      cond do
        function_exported?(provider, :get_cleanup_headers, 1) ->
          case provider.get_cleanup_headers(state) do
            {:ok, headers, _state} when is_list(headers) -> {:ok, headers}
            {:ok, headers} when is_list(headers) -> {:ok, headers}
            _ -> {:error, {:cleanup_denied, :cleanup_grant_required}}
          end

        true ->
          {:error, {:cleanup_denied, :cleanup_grant_required}}
      end
    catch
      :exit, :mcp_credentials_unavailable -> {:error, :mcp_credentials_unavailable}
      _, _ -> {:error, {:cleanup_denied, :cleanup_grant_required}}
    end
  end

  defp admit_cleanup(nil, _stage, _permission), do: :ok

  defp admit_cleanup(admission, stage, permission) when stage in [:prepare, :submit] do
    try do
      case admission.(:delete, stage, permission) do
        :ok -> :ok
        _ -> {:error, {:cleanup_denied, :session_retired}}
      end
    rescue
      _ -> {:error, {:cleanup_denied, :session_retired}}
    catch
      _, _ -> {:error, {:cleanup_denied, :session_retired}}
    end
  end

  defp cleanup_permission(context) do
    case context do
      %{cleanup_context: permission} -> permission
      %{"cleanup_context" => permission} -> permission
      _ -> nil
    end
  end

  defp admit_request(nil, _context, _stage), do: :ok

  defp admit_request(admission, context, stage) do
    method =
      case Map.get(context, :http_method) do
        "DELETE" -> :delete
        "GET" -> :get
        _ -> :post
      end

    try do
      case admission.(method, stage, nil) do
        :ok -> :ok
        _ -> {:error, :session_retired}
      end
    rescue
      _ -> {:error, :session_retired}
    catch
      _, _ -> {:error, :session_retired}
    end
  end

  defp integration_pid(opts) do
    case Keyword.get(opts, :vxpipe_integration) do
      pid when is_pid(pid) -> pid
      _ -> nil
    end
  end

  defp dns_resolver(opts) do
    dns_timeout =
      Keyword.get(opts, :dns_timeout, Keyword.get(opts, :dns_timeout_ms, 1_000))

    case Keyword.get(opts, :dns_resolver) do
      nil -> nil
      resolver when is_function(resolver, 1) -> resolver
      resolver when is_function(resolver, 2) -> fn host -> resolver.(host, dns_timeout) end
      _ -> nil
    end
  end

  defp maybe_put_resolver(base, nil), do: base
  defp maybe_put_resolver(base, resolver), do: Keyword.put(base, :resolver, resolver)
end
