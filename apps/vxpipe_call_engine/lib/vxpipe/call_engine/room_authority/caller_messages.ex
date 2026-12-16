defmodule Vxpipe.CallEngine.RoomAuthority.CallerMessages do
  @moduledoc """
  The caller messages visible to each data request binding on this attachment.
  A partial export could change what an external app decides, so an overflow
  disables export for this recipient until the caller detaches.
  """
  alias Vxpipe.CallEngine.AgentRuntime.Correlation
  alias Vxpipe.CallEngine.DataRequest.CallerMessage
  alias Vxpipe.CallEngine.Event.ParticipantTranscription
  alias Vxpipe.CallEngine.Tool.Context

  @derive {Inspect, only: [:count, :bytes]}
  defstruct bytes: 0, count: 0, reversed: [], seen: MapSet.new()

  def observer(%{text_capability: %{participant_id: agent}} = state, command) do
    if configured?(state, agent, command.participant_id),
      do: {self(), %CallerMessage{id: make_ref(), text: command.content}}
  end

  def observer(_, _), do: nil

  # The admitted turn may have already been interrupted. Its token
  # retains the actual input even if a later command reuses both IDs.
  def admitted(
        state,
        %Correlation{tool_context: %Context{request_origin: :caller} = ctx},
        %CallerMessage{id: ref} = message
      )
      when is_reference(ref) do
    with %{participant_id: agent, activation_id: activation} <- state.text_capability,
         true <-
           agent == ctx.agent_participant_id and activation == ctx.activation_id and
             ctx.incarnation_id == state.snapshot.incarnation_id do
      capture(state, agent, ctx.source_participant_id, ctx.connection_id, ctx.attachment, message)
    else
      _ -> state
    end
  end

  def admitted(state, _, _), do: state

  defp configured?(
         %{participant_transfer_runtime: %{plan: %{data_requests: bindings} = plan}},
         agent,
         caller
       )
       when map_size(bindings) > 0 do
    Map.fetch!(plan.participants, plan.entry_caller).participant_id == caller and
      Enum.any?(bindings, fn {key, _} ->
        Map.fetch!(plan.participants, key).participant_id == agent
      end)
  end

  defp configured?(_, _, _), do: false

  # Native transcripts can come from the provider or the selected
  # external recognizer. Use the same routing decision as publication.
  def recipient(
        %{speech_to_speech_capability: %{participant_id: agent}} = state,
        %ParticipantTranscription{final: true} = event
      ) do
    if configured?(state, agent, event.participant_id), do: agent
  end

  def recipient(_, _), do: nil

  def transcript(state, event, %MapSet{} = recipients) do
    with agent when is_binary(agent) <- recipient(state, event),
         true <- visible?(MapSet.member?(recipients, agent), event.text != ""),
         %{attachment: attachment} <- Map.get(state.connections, event.connection_id) do
      capture(state, agent, event.participant_id, event.connection_id, attachment, %CallerMessage{
        id: event.id,
        text: event.text
      })
    else
      _ -> state
    end
  end

  def transcript(state, _, _), do: state

  @doc false
  def visible?(true, true), do: true
  def visible?(_, _), do: false

  defp capture(state, agent, caller, id, attachment, message) do
    with %{attachment: ^attachment, participant_id: ^caller, admission: :main} <-
           Map.get(state.connections, id),
         true <- configured?(state, agent, caller) do
      key = {agent, id, attachment}
      log = Map.get(state.data_messages, key, %__MODULE__{})
      put_in(state.data_messages[key], append(log, message))
    else
      _ -> state
    end
  end

  defp append(%{reversed: nil} = log, _), do: log

  defp append(log, %CallerMessage{id: id, text: text}) do
    bytes = log.bytes + byte_size(text)
    count = log.count + 1

    cond do
      MapSet.member?(log.seen, id) ->
        log

      fits?(bytes, count) and String.valid?(text) ->
        %{
          log
          | count: count,
            bytes: bytes,
            reversed: [:binary.copy(text) | log.reversed],
            seen: MapSet.put(log.seen, id)
        }

      true ->
        %{log | reversed: nil, seen: MapSet.new()}
    end
  end

  @doc false
  def fits?(bytes, count), do: bytes <= 65_536 and count <= 128

  def snapshot(state, ctx) do
    key = {ctx.agent_participant_id, ctx.connection_id, ctx.attachment}
    Map.get(state.data_messages, key, %__MODULE__{})
  end

  def complete?(%__MODULE__{reversed: entries}), do: is_list(entries)
  def messages(%__MODULE__{reversed: entries}), do: Enum.reverse(entries)

  def detached(state, id) do
    logs = Map.reject(state.data_messages, fn {{_, connection, _}, _} -> connection == id end)
    %{state | data_messages: logs}
  end
end
