defmodule Vxpipe.MCP.OAuthHttpClient do
  @moduledoc """
  Owned pinned Mint client for OAuth metadata and protocol requests.

  The connection is pinned to a pre-validated address while TLS SNI and the
  HTTP Host header keep the original hostname, so DNS cannot be re-resolved
  between validation and connection. Response bodies stream under a bounded
  deadline with enforced size limits.

  Connection pinning, bounded receive, and response-limit helpers are adapted
  from ExMCP's pinned HTTP client (MIT, Copyright (c) 2025 ExMCP Contributors);
  see NOTICE.
  """

  alias Vxpipe.MCP.OAuthTrustStore

  def get(%URI{} = uri, address, opts) do
    scheme = String.to_existing_atom(uri.scheme)
    port = uri.port || default_port(scheme)
    timeout = opts[:request_timeout_ms]
    max_bytes = opts[:max_response_bytes]
    pinned = address |> :inet.ntoa() |> to_string()

    with {:ok, transport_opts} <- pinned_transport_opts(scheme, address, opts),
         {:ok, conn} <-
           Mint.HTTP1.connect(scheme, pinned, port,
             hostname: uri.host,
             mode: :passive,
             transport_opts: transport_opts
           ) do
      get_and_receive(conn, uri, opts[:request_headers], timeout, max_bytes)
    else
      {:error, _} -> {:error, :fetch_failed}
    end
  rescue
    _ -> {:error, :fetch_failed}
  catch
    _, _ -> {:error, :fetch_failed}
  end

  def protocol_request(method, %URI{} = uri, address, request, http_options, opts)
      when method in [:get, :post, :put, :delete] do
    with {:ok, headers, body} <- request_parts(request),
         {:ok, conn} <- protocol_connect(uri, address, http_options, opts) do
      protocol_receive(conn, method, uri, headers, body, opts)
    end
  rescue
    _ -> {:error, :request_failed}
  catch
    _, _ -> {:error, :request_failed}
  end

  defp get_and_receive(conn, uri, headers, timeout, max_bytes) do
    result =
      case Mint.HTTP1.request(conn, "GET", request_target(uri), headers, nil) do
        {:ok, next_conn, ref} ->
          limits = [max_bytes: max_bytes, validate_headers: get_policy(max_bytes)]

          case receive_response(
                 next_conn,
                 ref,
                 empty(),
                 deadline_ms(timeout),
                 limits,
                 :fetch_failed
               ) do
            {:ok, completed} ->
              {:ok,
               %{status: completed.status, headers: completed.headers, body: body(completed)}}

            {:error, reason} ->
              {:error, reason}
          end

        {:error, _conn, _reason} ->
          {:error, :fetch_failed}
      end

    _ = Mint.HTTP1.close(conn)
    result
  end

  defp protocol_receive(conn, method, uri, headers, body, opts) do
    timeout = Keyword.fetch!(opts, :request_timeout_ms)
    max_bytes = Keyword.fetch!(opts, :max_response_bytes)
    limits = [max_bytes: max_bytes, validate_headers: protocol_policy(max_bytes)]
    deadline = deadline_ms(timeout)

    case Mint.HTTP1.request(conn, method_name(method), request_target(uri), headers, body) do
      {:ok, next_conn, ref} ->
        receive_response(next_conn, ref, empty(), deadline, limits, :request_failed)

      {:error, _conn, _reason} ->
        {:error, :request_failed}
    end
    |> case do
      {:ok, %{status: status} = completed} when is_integer(status) ->
        {:ok, format(completed)}

      {:ok, _} ->
        {:error, :invalid_response}

      {:error, reason} ->
        {:error, reason}
    end
  after
    _ = Mint.HTTP1.close(conn)
  end

  defp receive_response(conn, ref, acc, deadline, limits, failure) do
    case Mint.HTTP1.recv(conn, 0, remaining_ms(deadline)) do
      {:ok, next_conn, events} ->
        case reduce(events, ref, acc, limits) do
          {:done, completed} ->
            {:ok, completed}

          {:cont, updated} ->
            receive_response(next_conn, ref, updated, deadline, limits, failure)

          {:error, reason} ->
            {:error, reason}
        end

      {:error, _conn, _reason, _events} ->
        {:error, failure}
    end
  end

  defp get_policy(max_bytes) do
    fn batch, _all ->
      if content_length_too_large?(batch, max_bytes),
        do: {:error, :response_too_large},
        else: :ok
    end
  end

  defp protocol_connect(uri, address, http_options, opts) do
    scheme = String.to_existing_atom(uri.scheme)
    port = uri.port || default_port(scheme)
    pinned = address |> :inet.ntoa() |> to_string()

    extra =
      http_options
      |> Keyword.get(:ssl, [])
      |> Keyword.put(:send_timeout, Keyword.fetch!(opts, :request_timeout_ms))
      |> Keyword.put(:send_timeout_close, true)

    with {:ok, transport_opts} <- pinned_transport_opts(scheme, address, opts, extra) do
      Mint.HTTP1.connect(scheme, pinned, port,
        hostname: uri.host,
        mode: :passive,
        transport_opts: transport_opts,
        max_header_list_size: Keyword.fetch!(opts, :max_header_bytes),
        optional_responses: [:status_reason]
      )
    end
  end

  defp protocol_policy(max_bytes) do
    fn batch, _all ->
      cond do
        compressed?(batch) -> {:error, :compressed_response}
        strict_length?(batch, max_bytes) -> {:error, :response_too_large}
        true -> :ok
      end
    end
  end

  defp format(response) do
    {{~c"HTTP/1.1", response.status, String.to_charlist(response.reason)}, response.headers,
     body(response)}
  end

  defp request_parts({_url, headers}) do
    {:ok, normalize(headers), nil}
  end

  defp request_parts({_url, headers, content_type, body}) do
    headers =
      headers |> normalize() |> put_missing("content-type", to_string(content_type))

    {:ok, headers, IO.iodata_to_binary(body)}
  rescue
    _ -> {:error, :invalid_request}
  end

  defp request_parts(_), do: {:error, :invalid_request}

  defp put_missing(headers, name, value) do
    if Enum.any?(headers, fn {k, _} -> k == name end),
      do: headers,
      else: [{name, value} | headers]
  end

  defp normalize(headers),
    do: Enum.map(headers, fn {k, v} -> {to_string(k) |> String.downcase(), to_string(v)} end)

  defp empty, do: %{status: nil, reason: "", headers: [], chunks: [], size: 0}

  defp body(%{chunks: chunks}), do: chunks |> Enum.reverse() |> IO.iodata_to_binary()

  defp reduce(events, ref, acc, limits) do
    max_bytes = Keyword.fetch!(limits, :max_bytes)
    validate = Keyword.get(limits, :validate_headers, fn _, _ -> :ok end)

    events
    |> Enum.reduce_while(acc, fn
      {:status, ^ref, status}, a ->
        {:cont, %{a | status: status}}

      {:status_reason, ^ref, reason}, a ->
        {:cont, %{a | reason: reason}}

      {:headers, ^ref, headers}, a ->
        headers = normalize(headers)
        all = a.headers ++ headers

        case validate.(headers, all) do
          :ok -> {:cont, %{a | headers: all}}
          {:error, reason} -> {:halt, {:error, reason}}
        end

      {:data, ^ref, data}, a ->
        size = a.size + byte_size(data)

        if size > max_bytes,
          do: {:halt, {:error, :response_too_large}},
          else: {:cont, %{a | chunks: [data | a.chunks], size: size}}

      {:done, ^ref}, a ->
        {:halt, {:done, a}}

      _event, a ->
        {:cont, a}
    end)
    |> case do
      {:done, _} = done -> done
      {:error, _} = error -> error
      %{} = open -> {:cont, open}
    end
  end

  defp content_length_too_large?(headers, max_bytes) do
    Enum.any?(headers, fn
      {"content-length", value} ->
        case Integer.parse(value) do
          {length, ""} -> length > max_bytes
          _ -> true
        end

      _ ->
        false
    end)
  end

  defp strict_length?(headers, max_bytes) do
    values = for {"content-length", value} <- headers, do: String.trim(value)

    case values do
      [] ->
        false

      [value] ->
        case Integer.parse(value) do
          {length, ""} when length >= 0 -> length > max_bytes
          _ -> true
        end

      _multiple ->
        true
    end
  end

  defp compressed?(headers) do
    Enum.any?(headers, fn
      {"content-encoding", value} -> String.downcase(String.trim(value)) not in ["", "identity"]
      _ -> false
    end)
  end

  defp request_target(%URI{path: path, query: nil}), do: path_or_root(path)
  defp request_target(%URI{path: path, query: query}), do: path_or_root(path) <> "?" <> query
  defp path_or_root(path) when path in [nil, ""], do: "/"
  defp path_or_root(path), do: path

  defp method_name(method), do: method |> Atom.to_string() |> String.upcase()

  defp deadline_ms(timeout), do: System.monotonic_time(:millisecond) + timeout

  defp remaining_ms(deadline), do: max(deadline - System.monotonic_time(:millisecond), 0)

  defp default_port(:http), do: 80
  defp default_port(:https), do: 443

  defp address_family(address) when tuple_size(address) == 8, do: [inet4: false, inet6: true]
  defp address_family(_), do: [inet4: true, inet6: false]

  defp pinned_transport_opts(scheme, address, opts, extra \\ []) do
    base = [{:timeout, opts[:connect_timeout_ms]} | address_family(address)]

    base =
      case opts[:cacerts] do
        nil -> base
        cacerts -> [{:cacerts, cacerts} | base]
      end

    with {:ok, merged} <- with_trust_store(scheme, Keyword.merge(base, extra), opts) do
      {:ok, merged}
    end
  end

  defp with_trust_store(:https, transport_opts, opts) do
    if Keyword.get(transport_opts, :verify, :verify_peer) == :verify_peer and
         not Keyword.has_key?(transport_opts, :cacerts) and
         not Keyword.has_key?(transport_opts, :cacertfile) do
      case OAuthTrustStore.get(opts) do
        {:ok, cacerts} -> {:ok, Keyword.put(transport_opts, :cacerts, cacerts)}
        {:error, _} = error -> error
      end
    else
      {:ok, transport_opts}
    end
  end

  defp with_trust_store(_scheme, transport_opts, _opts), do: {:ok, transport_opts}
end
