defmodule Vxpipe.CallEngine.RoomAuthority.NativeTrigger do
  @moduledoc "Keeps only the last readable native caller final for transfer decisions."
  alias Vxpipe.CallEngine.Guardrails.TranscriptAccess
  alias Vxpipe.CallEngine.RoomAuthority.Client

  @derive {Inspect, only: [:command_id]}
  defstruct [:command_id, :revision, :text, :caller, :activation, :attachment]

  def recipient(
        %{
          speech_to_speech_capability: %{participant_id: agent, connection_id: id},
          participant_transfer_runtime: %{plan: plan}
        },
        %{final: true, connection_id: id}
      ) do
    if Enum.any?(plan.participants, fn
         {_, %{participant_id: ^agent, guardrails: %{before_outgoing_transfer: [_ | _]}}} -> true
         _ -> false
       end),
       do: agent
  end

  def recipient(_, _), do: nil

  def capture(state, event, policy, recipients) do
    with agent when is_binary(agent) <- recipient(state, event),
         true <- Vxpipe.CallEngine.RoomAuthority.NativeInput.latest(state) == event.command_id,
         %MapSet{} <- recipients,
         true <- MapSet.member?(recipients, agent),
         %{"media_policy_revision" => revision} <- policy,
         true <- byte_size(event.text) <= 8192,
         true <- String.trim(event.text) != "",
         %{attachment: attachment} <- state.connections[event.connection_id] do
      %{
        state
        | sts_trigger: %__MODULE__{
            command_id: event.command_id,
            revision: revision,
            text: event.text,
            caller: event.participant_id,
            attachment: attachment,
            activation: state.speech_to_speech_capability.activation_id
          }
      }
    else
      _ -> state
    end
  end

  def fetch(%{request_origin: :sts, native_turn: nil, reason: reason}) when is_binary(reason),
    do: {:error, :transfer_unavailable}

  def fetch(%{request_origin: :sts} = request) do
    GenServer.call(
      Client.via(request.tenant_id, request.room_id),
      {:native_trigger, request},
      500
    )
  catch
    :exit, _ -> {:error, :transfer_unavailable}
  end

  def fetch(_), do: {:ok, nil}

  # Only the existing tool invocation owns this bounded wait. Retirement
  # drops its waiter, leaving the caller turn free for independent tools.
  def admit(state, request, from) do
    case active(state, request) do
      {ref, pending} ->
        if waiting?(state, request.native_turn) and not Map.has_key?(pending, :trigger_waiter) do
          updated = Map.put(pending, :trigger_waiter, {request, from})
          {:noreply, put_in(state.sts_tool_calls[ref], updated)}
        else
          {:reply, evidence(state, request), state}
        end

      nil ->
        {:reply, {:error, :transfer_unavailable}, state}
    end
  end

  defp waiting?(state, id) when is_binary(id) do
    state.sts_last_input == {:recognizing, id} or
      (state.sts_last_input == id and
         match?([%{command_id: ^id}], Map.values(state.sts_caller_turns)))
  end

  defp waiting?(_, _), do: false

  def resume(state, id) do
    Enum.reduce(state.sts_tool_calls, state, fn
      {ref, %{trigger_waiter: {%{native_turn: ^id} = request, from}} = pending}, acc ->
        GenServer.reply(from, resolve(acc, request))
        put_in(acc.sts_tool_calls[ref], Map.delete(pending, :trigger_waiter))

      _, acc ->
        acc
    end)
  end

  def resolve(state, request) do
    if active(state, request), do: evidence(state, request), else: {:error, :transfer_unavailable}
  end

  defp active(state, request) do
    Enum.find(state.sts_tool_calls, fn {_, pending} ->
      pending.tool_call_id == request.tool_call_id and
        pending.context.native_turn == request.native_turn and
        pending.agent_id == request.source_participant_id and
        pending.source.pid == request.source_capability
    end)
  end

  # A guard about destination policy can run without speech. It cannot authorize
  # a later turn, and an agent's transfer reason is never caller evidence.
  defp evidence(state, %{native_turn: nil}) do
    if state.sts_last_input == nil and map_size(state.sts_caller_turns) == 0,
      do: {:ok, nil},
      else: {:error, :transfer_unavailable}
  end

  defp evidence(state, request) do
    with %__MODULE__{} = input <- state.sts_trigger,
         true <- current?(state, request, input) do
      {:ok, %{"participant_id" => input.caller, "text" => input.text}}
    else
      _ -> {:error, :transfer_unavailable}
    end
  end

  def valid?(state, %{request_origin: :sts} = request),
    do: match?({:ok, _}, evidence(state, request))

  def valid?(_, _), do: true

  defp current?(state, request, input) do
    source = %{
      tenant_id: request.tenant_id,
      room_id: request.room_id,
      incarnation_id: request.incarnation_id,
      participant_id: request.source_participant_id
    }

    matches?(
      state.sts_last_input,
      request.native_turn,
      input.command_id,
      map_size(state.sts_caller_turns)
    ) and
      input.caller == request.caller_participant_id and
      input.activation == request.source_activation_id and
      input.attachment == request.attachment and
      state.snapshot.incarnation_id == request.incarnation_id and
      TranscriptAccess.input_route?(source, input.caller, input.revision)
  end

  @doc false
  def matches?(latest, proposed, captured, pending),
    do: pending == 0 and latest == proposed and proposed == captured
end
