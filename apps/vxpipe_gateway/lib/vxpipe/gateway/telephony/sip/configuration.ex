defmodule Vxpipe.Gateway.Telephony.SIP.Configuration do
  @moduledoc "Operator-owned SIP bindings. Cleartext is confined to a local server."
  alias Vxpipe.Gateway.HTTP.TelephonyIngressConfig
  alias Vxpipe.Gateway.Telephony.SIP.MediaNetwork
  alias Vxpipe.Gateway.Telephony.SIP.Trunk

  def children([], _), do: []

  def children(trunks, http) when is_list(trunks) do
    ingress =
      http
      |> Keyword.get(:telephony, [])
      |> Keyword.put(:enabled, true)
      |> TelephonyIngressConfig.init()

    configs = Enum.map(trunks, &trunk!/1)
    unique!(Enum.flat_map(configs, & &1[:numbers]))
    unique!(Enum.map(configs, & &1[:trunk]))
    unique!(Enum.map(configs, &{&1[:tenant], &1[:name]}))
    unique!(Enum.map(configs, &{&1[:ip], &1[:port]}))

    Enum.map(configs, fn config ->
      id = {Trunk, config[:tenant], config[:name]}
      Supervisor.child_spec({Trunk, {config, ingress}}, id: id)
    end)
  end

  def children(_, _), do: invalid!()

  def trunk!(trunk) do
    allowed =
      ~w(profile tenant service trunk domain bind peers numbers media_ip media_ports remote_media_ips remote_media_ports advertised advertised_media_ip)

    [] = Map.keys(trunk) -- allowed
    {ip, port} = endpoint(trunk["bind"])
    domain = trunk["domain"]
    true = byte_size(domain) <= 253 and Regex.match?(~r/\A[a-zA-Z0-9][a-zA-Z0-9.-]*\z/, domain)
    true = Enum.all?(~w(tenant service trunk), &(is_binary(trunk[&1]) and trunk[&1] != ""))
    numbers = trunk["numbers"]
    true = is_list(numbers) and Enum.all?(numbers, &Regex.match?(~r/\A\+[1-9][0-9]{1,14}\z/, &1))
    peers = Enum.map(trunk["peers"], &endpoint/1)
    true = length(peers) in 1..64
    addresses = Enum.map(trunk["remote_media_ips"], &MediaNetwork.parse!/1)
    true = length(addresses) in 1..1024
    ports = range(trunk["media_ports"])
    true = rem(ports.first, 2) == 0 and rem(ports.last, 2) == 1 and Range.size(ports) <= 2048
    media_ip = address(trunk["media_ip"])
    advertised_media = address(Map.get(trunk, "advertised_media_ip", trunk["media_ip"]))

    options = [
      tenant: trunk["tenant"],
      name: trunk["service"],
      trunk: trunk["trunk"],
      domain: domain,
      ip: ip,
      port: port,
      peers: peers,
      numbers: numbers,
      media_ip: media_ip,
      advertised_media_ip: advertised_media,
      media_ports: ports,
      remote_media_ips: addresses,
      remote_media_ports: range(trunk["remote_media_ports"])
    ]

    options = advertised(options, trunk["advertised"])

    case Map.fetch(trunk, "profile") do
      :error ->
        true = local?(options)
        options

      {:ok, "telnyx_tls"} ->
        secure = Keyword.merge(options, transport: :tls, media: :srtp)
        true = telnyx?(secure)
        secure
    end
  rescue
    _ -> invalid!()
  end

  defp advertised(options, nil), do: options

  defp advertised(options, value) do
    {host, port} = endpoint(value)
    Keyword.put(options, :advertised, {to_string(:inet.ntoa(host)), port})
  end

  def telnyx?(options) do
    options[:domain] == "sip.telnyx.eu" and options[:transport] == :tls and
      options[:media] == :srtp and options[:peers] != [] and
      Enum.all?(options[:peers], &match?({{185, 246, 41, n}, 5061} when n in [140, 141], &1))
  end

  @loopback {127, 0, 0, 1}
  def local?(options) do
    signaling =
      options[:ip] == @loopback and
        (is_nil(options[:advertised]) or match?({"127.0.0.1", _}, options[:advertised])) and
        Enum.all?(options[:peers], &match?({@loopback, _}, &1))

    media =
      options[:media_ip] == @loopback and
        Keyword.get(options, :advertised_media_ip, @loopback) == @loopback and
        Enum.all?(options[:remote_media_ips], &(&1 == @loopback))

    local_transport?(signaling, media)
  end

  @doc false
  def local_transport?(true, true), do: true
  def local_transport?(_, _), do: false

  defp unique!(values) do
    if Enum.uniq(values) != values, do: invalid!()
  end

  defp endpoint([host, port]) when port in 1..65535, do: {address(host), port}

  defp range([low, high])
       when low in 1..65535 and high >= low and high <= 65535 and is_integer(high), do: low..high

  defp address(host) do
    {:ok, {a, _, _, _} = ip} = :inet.parse_ipv4strict_address(String.to_charlist(host))
    true = a in 1..223
    ip
  end

  defp invalid!,
    do: raise(ArgumentError, "invalid or overlapping VXPIPE_SIP_TRUNKS configuration")
end
