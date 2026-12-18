defmodule Vxpipe.Providers.TelephonyConnection do
  @moduledoc "Fixed carrier connection profiles and their supported leg operations."

  @defaults %{telnyx: :call_control, twilio: :media_streams}
  @features %{
    telnyx: [:detection, :keypad, :playback, :transfer, :recovery],
    twilio: [:detection, :keypad, :transfer]
  }
  @additional Application.compile_env(:vxpipe_providers, :additional_telephony_connections, %{})

  def stored(provider, type, features) do
    case connection_key(provider, type) do
      {:ok, carrier, selected} -> stored_type(carrier, selected, features)
      error -> error
    end
  end

  @doc false
  def connection_key("asterisk", "sip"), do: {:ok, :asterisk, "sip"}
  def connection_key("telnyx", type), do: {:ok, :telnyx, type}
  def connection_key("twilio", type), do: {:ok, :twilio, type}
  def connection_key(_, _), do: {:error, :unsupported_telephony_connection}

  defp stored_type(provider, nil, features), do: resolve(provider, :default, features)

  defp stored_type(provider, type, features) do
    types = Map.to_list(@defaults) ++ Map.keys(@additional)

    case Enum.find(types, fn {carrier, name} ->
           carrier == provider and Atom.to_string(name) == type
         end) do
      {^provider, name} -> resolve(provider, name, features)
      nil -> {:error, :unsupported_telephony_connection}
    end
  end

  def resolve(provider, type, required \\ [])

  def resolve(provider, type, required)
      when is_map_key(@defaults, provider) and is_list(required) do
    default = Map.fetch!(@defaults, provider)
    type = if type == :default, do: default, else: type

    select(provider, type, default, required)
  end

  def resolve(:asterisk, :sip, required) when is_list(required),
    do: select(:asterisk, :sip, nil, required)

  def resolve(_, _, _), do: {:error, :unsupported_telephony_connection}

  defp select(provider, type, default, required) do
    with {:ok, {profile, transport, features}} <- lookup(provider, type, default),
         true <- Enum.all?(required, &(&1 in features)) do
      {:ok, %{type: type, profile: profile, transport: transport, capabilities: features}}
    else
      _ -> {:error, :unsupported_telephony_connection}
    end
  end

  defp lookup(provider, default, default) do
    with {:ok, profile} <-
           Vxpipe.Providers.Registry.fetch_capability(Atom.to_string(provider), :telephony) do
      {:ok, {profile, :web, Map.fetch!(@features, provider)}}
    end
  end

  defp lookup(provider, type, _default) do
    Enum.find_value(@additional, :error, fn
      {{^provider, ^type}, profile} -> {:ok, profile}
      _ -> nil
    end)
  end
end
