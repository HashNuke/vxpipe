defmodule Vxpipe.CallEngine.Entry.OpeningVoice do
  @moduledoc false

  alias Vxpipe.CallEngine.Entry.CapabilitySupervisor
  alias Vxpipe.CallEngine.Media.RoomFormat
  alias Vxpipe.CallEngine.PlanStartup
  alias Vxpipe.CallEngine.RoomAuthority.StartupProbe

  def prepare(%{opening: %{type: :text}}, activation, plan, options, deadline) do
    room = self()
    token = make_ref()
    incarnation = Keyword.fetch!(options, :incarnation_id)

    job = fn ->
      result = start_voice(plan, options, activation, room, incarnation, deadline)
      send(room, {:entry_opening_prepared, activation, token, result})
    end

    child = Supervisor.child_spec({Task, job}, restart: :temporary)

    with {:ok, pid} <-
           DynamicSupervisor.start_child(CapabilitySupervisor.whereis(activation), child) do
      {:ok, %{token: token, monitor: Process.monitor(pid)}}
    end
  end

  def prepare(_entry, _activation, _plan, _options, _deadline), do: {:ok, nil}

  defp start_voice(plan, options, activation, owner, incarnation, deadline) do
    with {:ok, runtime} <- PlanStartup.opening_runtime(plan, options),
         runtime = %{runtime | activation_id: activation},
         {:ok, voice} <-
           CapabilitySupervisor.start_text_to_speech(activation, owner, runtime, incarnation),
         :ok <- StartupProbe.opening_voice(voice, incarnation, deadline) do
      {:ok,
       %{
         activation_id: activation,
         participant_id: runtime.participant_id,
         pid: voice,
         monitor: nil,
         asset_cache_identity:
           Map.put(
             runtime.asset_cache_identity,
             "room_format",
             RoomFormat.for_incarnation(incarnation)
           )
       }}
    end
  end
end
