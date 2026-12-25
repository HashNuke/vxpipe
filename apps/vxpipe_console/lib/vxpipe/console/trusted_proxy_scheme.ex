defmodule Vxpipe.Console.TrustedProxyScheme do
  @moduledoc "Trusts HTTPS forwarding from loopback or an explicitly configured managed ingress."

  @behaviour Plug

  alias Plug.Conn

  @loopback_addresses [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}]

  @impl true
  def init(options), do: options

  @impl true
  def call(%Conn{remote_ip: remote_ip} = conn, _options) when remote_ip in @loopback_addresses do
    case Conn.get_req_header(conn, "x-forwarded-proto") do
      ["https"] -> %{conn | scheme: :https, port: 443}
      _other -> conn
    end
  end

  def call(%Conn{} = conn, _options) do
    if managed_client(conn), do: %{conn | scheme: :https, port: 443}, else: conn
  end

  # Managed ingress must overwrite both headers and be the only public route.
  def managed_client(%Conn{host: host} = conn) when is_binary(host) do
    with ^host <- Application.get_env(:vxpipe_console, :managed_proxy_host),
         ["https"] <- Conn.get_req_header(conn, "x-forwarded-proto"),
         [ip] <- Conn.get_req_header(conn, "x-real-ip"),
         {:ok, address} <- :inet.parse_strict_address(:binary.bin_to_list(ip)) do
      address
    else
      _ -> nil
    end
  end

  def managed_client(_conn), do: nil
end
