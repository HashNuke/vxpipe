defmodule Vxpipe.CallEngine.Capability.SpeechToSpeech.DataOutput do
  @moduledoc """
  Confirms the end of a native announcement after physical playback.
  Continuous streams can produce several independent audio bursts. The
  provider knows when it still has audio that the room cannot see yet.
  """
  alias Vxpipe.CallEngine.Speech.Session

  def available?(%{data_wait_id: id}) when is_binary(id), do: true

  def available?(state) do
    is_nil(state.active_output) and state.pending_turns == [] and
      Enum.all?(state.tool_calls, fn {_, tool} -> tool.name == "data_request" end) and
      boundary(state) not in [:busy, :unavailable]
  end

  def settled(%{data_wait_id: id} = state, output, played) when is_binary(id) do
    probe = {id, output.provider_turn, output.owner_sequence, played}
    check(state, probe, false, 50)
  end

  def settled(%{data_retry_id: id} = state, output, played) when is_binary(id) do
    check(state, {{:retry, id}, output.provider_turn, output.owner_sequence, played}, false, 50)
  end

  def settled(_, _, _), do: :ok

  # Once a later burst is admitted its completion owns the next check.
  # The room additionally matches the request, capability and turn sequence.
  def check(
        %{active_output: nil, data_output_sequence: sequence} = state,
        {id, turn, sequence, played} = probe,
        quiet?,
        delay
      )
      when state.data_wait_id == id or
             (is_nil(state.data_wait_id) and id == {:retry, state.data_retry_id}) do
    status = if state.pending_turns == [], do: boundary(state), else: :busy

    case assessment(status, quiet?) do
      :recheck ->
        # A slow probe is not a playback interruption. The capability
        # monitor owns provider loss, and newer turns retire this probe.
        Process.send_after(self(), {:data_output, probe, false, min(delay * 2, 250)}, delay)

      {:quiet, ms} ->
        Process.send_after(self(), {:data_output, probe, true, 50}, ms)

      :confirm ->
        send(state.owner, {:vxpipe_sts_data_reply, self(), id, {:played, turn, sequence}, played})
    end
  end

  def check(_, _, _, _), do: :ok

  @doc false
  def assessment(:idle, _), do: :confirm
  def assessment({:quiet, _}, true), do: :confirm
  def assessment({:quiet, ms}, false), do: {:quiet, ms}
  def assessment(_, _), do: :recheck

  defp boundary(state) do
    if function_exported?(state.provider, :data_output_boundary, 1) do
      state.provider.data_output_boundary(Session.provider(state.session))
    else
      :idle
    end
  catch
    :exit, _ -> :unavailable
  end
end
