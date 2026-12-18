defmodule Vxpipe.Gateway.Telephony.SIP.Asterisk.Server do
  @moduledoc """
  Operator-supplied PBX policy. A tenant can select a TLS name and port.
  Signaling and media connect only to the corresponding fixed private IP.
  """
  @fields ~w(server port ip bind ca_file media_ports remote_media_ports realm diagnostic_caller)

  def parse!(entries) when is_list(entries) do
    Map.new(entries, fn entry ->
      [] = Map.keys(entry) -- @fields
      domain = entry["server"]
      {:ok, ^domain} = Sipper.Credential.normalize_host(domain)
      true = is_binary(domain)
      port = entry["port"]
      true = port in 1..65535
      peer = address(entry["ip"])
      bind = address(entry["bind"])
      path = entry["ca_file"]
      true = Path.type(path) == :absolute
      realm = Map.get(entry, "realm", domain)
      true = is_binary(realm) and byte_size(realm) in 1..253 and String.printable?(realm)
      diagnostic = entry["diagnostic_caller"]

      true =
        is_nil(diagnostic) or Vxpipe.CallEngine.Telephony.AsteriskAccount.extension?(diagnostic)

      ports = range(entry["media_ports"])
      true = rem(ports.first, 2) == 0 and rem(ports.last, 2) == 1 and Range.size(ports) <= 2048

      {{domain, port},
       %{
         domain: domain,
         diagnostic_caller: diagnostic,
         realm: realm,
         peers: [{peer, port}],
         ip: bind,
         ca_file: path,
         media_ip: bind,
         media_ports: ports,
         remote_media_ips: [peer],
         remote_media_ports: range(entry["remote_media_ports"]),
         media: :srtp,
         transport: :tls
       }}
    end)
    |> unique!(length(entries))
  rescue
    _ -> raise ArgumentError, "invalid or overlapping VXPIPE_ASTERISK_SERVERS configuration"
  end

  def lookup(servers, domain, port), do: Map.fetch(servers, {domain, port})

  defp unique!(servers, count) when map_size(servers) == count do
    peers = Enum.flat_map(servers, fn {_, entry} -> entry.peers end)
    true = Enum.uniq(peers) == peers
    servers
  end

  defp range([low, high]) when low in 1..65534 and high in 2..65535 and low < high, do: low..high

  defp address(host) do
    {:ok, ip} = :inet.parse_ipv4strict_address(String.to_charlist(host))
    true = private?(ip)
    ip
  end

  @doc false
  def private?({10, _, _, _}), do: true
  def private?({172, n, _, _}) when n in 16..31, do: true
  def private?({192, 168, _, _}), do: true
  def private?(_), do: false
end
