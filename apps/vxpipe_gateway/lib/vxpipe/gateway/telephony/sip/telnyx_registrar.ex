defmodule Vxpipe.Gateway.Telephony.SIP.TelnyxRegistrar do
  @moduledoc "Fixed TLS signaling regions from https://sip.telnyx.com/. Media policy is separate."
  @regions %{
    "eu" => {"sip.telnyx.eu", [{{185, 246, 41, 140}, 5061}, {{185, 246, 41, 141}, 5061}]},
    "us" => {"sip.telnyx.com", [{{192, 76, 120, 10}, 5061}, {{64, 16, 250, 10}, 5061}]}
  }

  def domain(region), do: @regions |> Map.fetch!(region) |> elem(0)
  def peers(region), do: @regions |> Map.fetch!(region) |> elem(1)

  def defaults(%{"profile" => "telnyx_tls"} = config) do
    region = Map.get(config, "region", "eu")
    expected = domain(region)
    ^expected = Map.get(config, "domain", expected)
    endpoints = for {ip, port} <- peers(region), do: [to_string(:inet.ntoa(ip)), port]

    config
    |> Map.delete("region")
    |> Map.put("domain", expected)
    |> Map.put_new("peers", endpoints)
  end

  def defaults(config), do: config

  def valid?(domain, peers) when is_list(peers) and length(peers) in 1..2 do
    Enum.any?(@regions, fn {_, {name, allowed}} -> domain == name and peers -- allowed == [] end)
  end

  def valid?(_, _), do: false

  # Only an explicitly unavailable registrar may advance within this list.
  # The first successful account owns its binding for its entire lifetime.
  def connect([first | rest], attempt) do
    case attempt.(first) do
      {:stop, reason} = failure when rest != [] ->
        if advance?(reason), do: connect(rest, attempt), else: failure

      result ->
        result
    end
  end

  def advance?(:network), do: true
  def advance?(_), do: false
end
