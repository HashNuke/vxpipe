defmodule Vxpipe.CallEngine.DataRequest.Webhook do
  @moduledoc """
  One delivery attempt. Resolve on every attempt and pass only an IP tuple to
  the transport. Retain the original host for TLS verification and HTTP Host.
  """
  alias Vxpipe.CallEngine.OpeningAudio.{DNSResolver, NetworkAddressPolicy}

  @max_body 262_144
  @max_response 65_536

  @doc false
  def fits?(size), do: size <= @max_body

  def post(url, headers, body, options \\ [])
  def post(_, _, body, _) when not is_binary(body), do: {:error, :invalid_payload}
  def post(_, _, body, _) when byte_size(body) > @max_body, do: {:error, :payload_too_large}

  def post(url, headers, body, options) do
    resolver = Keyword.get(options, :resolver, &DNSResolver.resolve(&1, []))
    transport = Keyword.get(options, :transport, {:mint, &Mint.HTTP1.connect/4})
    deadline = System.monotonic_time(:millisecond) + Keyword.get(options, :timeout, 5000)

    with {:ok, %URI{scheme: "https", host: host, userinfo: nil, fragment: nil, port: port} = uri}
         when host not in [nil, ""] and port in 1..65535 <- URI.new(url),
         {:ok, timeout} <- remaining(deadline),
         {:ok, addresses} <- resolve(host, resolver, timeout),
         {:ok, address} <- NetworkAddressPolicy.select_public(addresses),
         false <- Enum.any?(addresses, &reserved?/1),
         {:ok, _} <- remaining(deadline) do
      path = if uri.query, do: (uri.path || "/") <> "?" <> uri.query, else: uri.path || "/"

      case transmit(transport, address, uri, path, headers, body, deadline) do
        :stopped -> :stopped
        :failed -> :failed
        {:ok, status} -> classify(status)
        {:error, reason} -> failure(reason)
        {:error, _, reason} -> failure(reason)
        {:error, _, reason, _} -> failure(reason)
        _ -> :rejected
      end
    else
      {:error, reason} -> resolution_error(reason)
      _ -> {:error, :unsafe_destination}
    end
  end

  def classify(status) when status in 200..299, do: :accepted
  def classify(status) when status == 429 or status in 500..599, do: :retry
  def classify(_), do: :rejected

  @doc false
  def resolution_error(:host_not_found), do: :retry
  def resolution_error(:timeout), do: :retry
  def resolution_error(_), do: {:error, :unsafe_destination}

  defp failure(%Mint.TransportError{reason: reason}), do: failure(reason)

  defp failure(reason)
       when reason in [
              :timeout,
              :closed,
              :etimedout,
              :econnrefused,
              :econnreset,
              :econnaborted,
              :ehostunreach,
              :enetunreach,
              :enetdown,
              :epipe
            ],
       do: :retry

  defp failure(_), do: :rejected

  defp reserved?({192, 88, 99, _}), do: true
  defp reserved?({0, 0, 0, 0, 0, 0xFFFF, _, _}), do: true
  defp reserved?({0x3FFF, n, _, _, _, _, _, _}) when n < 0x1000, do: true
  defp reserved?(_), do: false

  defp resolve(host, resolver, timeout) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, ip} ->
        {:ok, [ip]}

      _ ->
        task = Task.async(fn -> lookup(resolver, host) end)

        case Task.yield(task, timeout) || Task.shutdown(task, :brutal_kill) do
          {:ok, result} -> result
          _ -> {:error, :host_not_found}
        end
    end
  end

  # Convert a resolver failure inside the linked task, before it can bring
  # down the delivery worker or log the destination in a task crash report.
  defp lookup(resolver, host) do
    resolver.(host)
  catch
    _, _ -> {:error, :host_not_found}
  end

  # Mint opens the pinned TLS connection before asking the writer for final
  # permission and freshly signed headers. A slow handshake cannot carry a
  # revoked or settled attempt through a cached authorization.
  defp headers(get) when is_function(get, 0), do: get.()
  defp headers(list) when is_list(list), do: {:ok, list}

  defp transmit(transport, address, uri, path, get, body, deadline)
       when is_function(transport, 6) do
    with {:ok, headers} <- headers(get),
         {:ok, _} <- remaining(deadline) do
      transport.(address, uri, path, headers, body, deadline)
    end
  end

  defp transmit({:mint, connect}, address, uri, path, get, body, deadline) do
    with {:ok, timeout} <- remaining(deadline),
         {:ok, conn} <-
           connect.(:https, address, uri.port,
             hostname: uri.host,
             mode: :passive,
             max_header_list_size: 16_384,
             transport_opts: [timeout: timeout]
           ) do
      try do
        with {:ok, headers} <- headers(get),
             {:ok, budget} <- remaining(deadline),
             :ok <- :ssl.setopts(Mint.HTTP1.get_socket(conn), send_timeout: budget),
             {:ok, _} <- remaining(deadline),
             {:ok, sent, ref} <- Mint.HTTP1.request(conn, "POST", path, headers, body) do
          receive_response(sent, ref, deadline, 0, nil)
        end
      after
        Mint.HTTP1.close(conn)
      end
    end
  end

  defp receive_response(conn, ref, deadline, size, status) do
    with {:ok, budget} <- remaining(deadline),
         {:ok, next, events} <- Mint.HTTP1.recv(conn, 0, budget) do
      case consume(events, ref, {size, status}) do
        {bytes, code} when is_integer(bytes) -> receive_response(next, ref, deadline, bytes, code)
        response -> response
      end
    end
  end

  defp remaining(deadline) do
    case deadline - System.monotonic_time(:millisecond) do
      budget when budget > 0 -> {:ok, budget}
      _ -> {:error, :timeout}
    end
  end

  @doc false
  def consume(events, ref, initial) do
    Enum.reduce_while(events, initial, fn
      {:status, ^ref, code}, {bytes, _} ->
        {:cont, {bytes, code}}

      {:data, ^ref, chunk}, {bytes, code} when bytes + byte_size(chunk) <= @max_response ->
        {:cont, {bytes + byte_size(chunk), code}}

      {:data, ^ref, _}, _ ->
        {:halt, {:error, :response_too_large}}

      {:done, ^ref}, {_, code} ->
        {:halt, {:ok, code}}

      _, acc ->
        {:cont, acc}
    end)
  end
end
