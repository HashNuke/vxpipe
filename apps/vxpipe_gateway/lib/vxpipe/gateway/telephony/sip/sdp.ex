defmodule Vxpipe.Gateway.Telephony.SIP.SDP do
  @moduledoc "Duplex G.722 or PCMU with optional RFC 4733 events on a single audio stream."

  alias ExSDP.Attribute.RTPMapping
  alias ExSDP.ConnectionData
  alias ExSDP.Media
  alias Vxpipe.Gateway.Telephony.SIP.MediaNetwork

  @invalid {:error, :incompatible_sdp}

  def description(ip, port, dtmf, key \\ nil, tag \\ 1, codecs \\ [:pcmu], digits \\ nil) do
    {profile, crypto} =
      case key do
        nil ->
          {"RTP/AVP", ""}

        <<_::240>> ->
          {"RTP/SAVP", "a=crypto:#{tag} AES_CM_128_HMAC_SHA1_80 inline:#{Base.encode64(key)}\r\n"}
      end

    host = :inet.ntoa(ip)
    id = :crypto.strong_rand_bytes(7) |> :binary.decode_unsigned()
    speech = Enum.map_join(codecs, " ", &payload/1)
    payloads = if dtmf, do: "#{speech} #{dtmf}", else: speech

    mappings =
      Enum.map_join(codecs, fn codec ->
        "a=rtpmap:#{payload(codec)} #{String.upcase(Atom.to_string(codec))}/8000\r\n"
      end)

    events =
      if dtmf,
        do:
          "a=rtpmap:#{dtmf} telephone-event/8000\r\na=fmtp:#{dtmf} #{if digits, do: Enum.join(digits, ","), else: "0-15"}\r\n",
        else: ""

    "v=0\r\no=- #{id} 1 IN IP4 #{host}\r\ns=-\r\nc=IN IP4 #{host}\r\nt=0 0\r\n" <>
      "m=audio #{port} #{profile} #{payloads}\r\n#{mappings}" <>
      crypto <> events <> "a=ptime:20\r\na=sendrecv\r\n"
  end

  def negotiate(body, addresses, ports, profile \\ :loopback, role \\ :offer, codecs \\ [:pcmu])

  def negotiate(body, addresses, ports, profile, role, codecs)
      when is_binary(body) and byte_size(body) <= 8192 do
    with {:ok, %ExSDP{version: 0, media: [media], encryption: nil} = sdp} <- ExSDP.parse(body),
         %Media{type: :audio, protocol: protocol, port_count: 1, encryption: nil} <- media,
         {:ok, codec} <- select(media.fmt, codecs),
         true <- unique_mappings?(media),
         {:ok, dtmf, digits} <- telephone_event(media),
         pts = for(c <- codecs, payload(c) in media.fmt, do: payload(c)),
         true <-
           role == :offer or Enum.all?(media.fmt, &(&1 in pts or (&1 == 101 and dtmf == 101))),
         true <- transport_allowed?(profile, protocol),
         {:ok, crypto} <- crypto(profile, media.attributes, role),
         %ConnectionData{address: {_, _, _, _} = ip, ttl: nil, address_count: nil} <-
           address(sdp, media),
         true <- adjacent_rtcp?(media, ip, ports),
         true <-
           admit?(
             MediaNetwork.allowed?(addresses, ip),
             media.port in ports,
             compatible?(sdp, media)
           ) do
      peer = Map.merge(%{ip: ip, port: media.port, codec: codec, dtmf: dtmf}, crypto)
      peer = if digits, do: Map.put(peer, :digits, digits), else: peer

      if role == :answer and length(pts) > 1,
        do: {:ok, Map.put(peer, :receive_pts, pts)},
        else: {:ok, peer}
    else
      _ -> @invalid
    end
  rescue
    ArgumentError -> @invalid
    MatchError -> @invalid
    FunctionClauseError -> @invalid
  end

  def negotiate(_, _, _, _, _, _), do: @invalid

  def payload(:pcmu), do: 0
  def payload(:g722), do: 9

  def choose(true, _), do: :g722
  def choose(false, true), do: :pcmu
  def choose(false, false), do: nil

  defp select(fmt, codecs) do
    codec = choose(9 in fmt and :g722 in codecs, 0 in fmt and :pcmu in codecs)
    if codec, do: {:ok, codec}, else: @invalid
  end

  defp unique_mappings?(media) do
    pts = for %RTPMapping{payload_type: pt} <- media.attributes, do: pt
    Enum.uniq(pts) == pts and Enum.uniq(media.fmt) == media.fmt
  end

  def transport_allowed?(:loopback, "RTP/AVP"), do: true
  def transport_allowed?(:srtp, "RTP/SAVP"), do: true
  def transport_allowed?(_, _), do: false

  # RFC 4568 §5.1. Offers may list alternatives. The answer selects
  # exactly one suite and echoes the selected tag.
  def crypto_count_allowed?(:offer, count), do: count in 1..16
  def crypto_count_allowed?(:answer, 1), do: true
  def crypto_count_allowed?(_, _), do: false

  defp crypto(profile, attributes, role) do
    values = for {"crypto", value} <- attributes, do: String.split(value)

    case {profile, values} do
      {:loopback, []} -> {:ok, %{}}
      {:srtp, values} -> select_crypto(values, role)
      _ -> @invalid
    end
  end

  defp select_crypto(values, role) do
    tags = for [tag, _, _ | _] <- values, Regex.match?(~r/\A[1-9][0-9]{0,8}\z/, tag), do: tag

    with true <- crypto_count_allowed?(role, length(values)),
         true <- length(Enum.uniq(tags)) == length(values),
         [tag, _, "inline:" <> data] <-
           Enum.find(values, &match?([_, "AES_CM_128_HMAC_SHA1_80", _], &1)),
         {:ok, <<_::240>> = key} <- Base.decode64(data) do
      {:ok, %{key: key, tag: String.to_integer(tag)}}
    else
      _ -> @invalid
    end
  end

  def admit?(true, true, true), do: true
  def admit?(_, _, _), do: false

  defp address(_, %{connection_data: %ConnectionData{} = connection}), do: connection
  defp address(sdp, %{connection_data: []}), do: sdp.connection_data
  defp address(_, %{connection_data: [connection]}), do: connection
  defp address(_, _), do: nil

  defp compatible?(sdp, media) do
    media.port > 0 and
      Enum.all?(sdp.attributes, &supported?/1) and
      Enum.all?(media.attributes, &supported_media?/1)
  end

  defp supported_media?({"crypto", _}), do: true
  defp supported_media?({"rtcp", _}), do: true
  defp supported_media?(attribute), do: supported?(attribute)

  # RFC 3605 §2.1, erratum 1050. This profile always uses the adjacent
  # RTCP port and never permits a second advertised destination.
  defp adjacent_rtcp?(media, ip, ports) do
    case for({"rtcp", value} <- media.attributes, do: value) do
      [] ->
        true

      [value] ->
        port = media.port + 1
        matching = value in [Integer.to_string(port), "#{port} IN IP4 #{:inet.ntoa(ip)}"]
        rtcp_allowed?(port in ports, matching)

      _ ->
        false
    end
  end

  @doc false
  def rtcp_allowed?(true, true), do: true
  def rtcp_allowed?(_, _), do: false

  defp supported?(%RTPMapping{payload_type: 9} = mapping),
    do:
      String.upcase(mapping.encoding, :ascii) == "G722" and mapping.clock_rate == 8000 and
        mapping.params in [nil, 1]

  defp supported?(%RTPMapping{payload_type: 0} = mapping),
    do:
      String.upcase(mapping.encoding, :ascii) == "PCMU" and mapping.clock_rate == 8000 and
        mapping.params in [nil, 1]

  defp supported?({:ptime, ms}), do: ms == 20
  defp supported?({:maxptime, ms}), do: ms >= 20
  defp supported?({"crypto", _}), do: false
  defp supported?({"rtcp", _}), do: false
  defp supported?(attribute), do: attribute not in [:inactive, :sendonly, :recvonly, :rtcp_mux]

  defp telephone_event(media) do
    events =
      for %RTPMapping{payload_type: pt, clock_rate: 8000, encoding: encoding, params: channels} <-
            media.attributes,
          pt in 96..127,
          pt in media.fmt,
          channels in [nil, 1],
          String.downcase(encoding, :ascii) == "telephone-event",
          do: pt

    case events do
      [pt] ->
        case for(%ExSDP.Attribute.FMTP{pt: ^pt} = attr <- media.attributes, do: attr.dtmf_tones) do
          [] -> {:ok, pt, nil}
          [tones] when is_binary(tones) -> agreed_digits(pt, tones)
          _ -> @invalid
        end

      [] ->
        {:ok, nil, nil}

      _ ->
        @invalid
    end
  end

  # ExSDP validates each tone and range as an unsigned byte.
  defp agreed_digits(pt, tones) do
    ranges =
      for item <- String.split(tones, ",") do
        case Enum.map(String.split(item, "-"), &String.to_integer/1) do
          [digit] -> digit..digit
          [first, last] -> first..last
        end
      end

    case Enum.filter(0..15, fn digit -> Enum.any?(ranges, &(digit in &1)) end) do
      digits when length(digits) == 16 -> {:ok, pt, nil}
      digits -> if 1 in digits, do: {:ok, pt, digits}, else: {:ok, nil, nil}
    end
  end
end
