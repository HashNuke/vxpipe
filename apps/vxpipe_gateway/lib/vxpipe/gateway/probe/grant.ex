defmodule Vxpipe.Gateway.Probe.Grant do
  @moduledoc false
  alias Vxpipe.Calls.ProbePolicy

  def allowed?(owner, match, fresh, current), do: owner and match and fresh and current
  def expired?(now, lease, cap), do: now >= lease or now >= cap

  def fetch(principal, participant, %{"transport" => "sip"} = input) when map_size(input) == 4,
    do: select(principal, participant, Map.delete(input, "transport"), "sip")

  def fetch(principal, participant, input), do: select(principal, participant, input, "web")

  defp select(
         principal,
         participant,
         %{"profile" => name, "revision" => revision, "request_id" => request} = input,
         transport
       )
       when map_size(input) == 3 and is_integer(revision) and revision > 0 and
              is_binary(name) and byte_size(name) in 1..96 and
              is_binary(request) and byte_size(request) in 1..128 do
    with {:ok, %{"revision" => ^revision} = profile} <- profile(name),
         true <- Map.get(profile, "transport", "web") == transport,
         true <- ProbePolicy.entitled?(principal, participant, profile) do
      {:ok, %{profile: profile, name: name, actor: principal, request: digest(request)}}
    else
      _ -> {:error, :probe_denied}
    end
  end

  defp select(_, _, _, _), do: {:error, :invalid_request}

  def current?(%{
        name: name,
        profile: profile,
        actor: actor,
        credential: credential,
        options: options
      }) do
    profile(name) == {:ok, profile} and ProbePolicy.current?(actor, credential, options)
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  def digest(secret), do: :crypto.hash(:sha256, secret)
  def credential("vxpk_" <> _ = key), do: {:platform, digest(key)}
  def credential(key), do: {:tenant, digest(key)}

  defp profile(name) do
    with profiles when is_map(profiles) <- Application.get_env(:vxpipe_gateway, :qa_profiles, %{}),
         %{"voice_id" => voice, "recording" => recording} = p
         when is_binary(voice) and
                byte_size(voice) in 1..128 and is_boolean(recording) <- Map.get(profiles, name),
         p =
           Map.merge(
             %{"lease_ms" => 15_000, "max_duration_ms" => 180_000, "max_characters" => 2000},
             p
           ),
         true <-
           p["lease_ms"] in 1000..30_000 and p["max_duration_ms"] in 1000..180_000 and
             p["max_characters"] in 1..4000 do
      {:ok, p}
    else
      _ -> :error
    end
  end
end
