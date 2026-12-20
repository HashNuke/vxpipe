defmodule Vxpipe.CallEngine.DataRequest.Ledger do
  @moduledoc """
  Participant tool lifecycles indexed by stable participant ID inside the
  incarnation's single variable writer. Activations do not own deadlines.
  """
  alias Vxpipe.CallEngine.DataRequest.{Attempt, Lifecycle}

  @derive {Inspect, only: []}
  defstruct [
    :caller_id,
    :connection,
    :room,
    :source,
    revoked: MapSet.new(),
    owners: %{},
    # Append-only for the incarnation. Each admitted ID reserves a receipt slot.
    attempts: %{},
    receipts: %{},
    api_receipts: 0,
    pending: %{},
    accepted: %{}
  ]

  def new(plan, options) do
    owners =
      Map.new(Map.get(plan, :data_requests, %{}), fn {key, binding} ->
        participant = Map.fetch!(plan.participants, key)

        {participant.participant_id,
         %{
           participant_key: key,
           activation_id: nil,
           binding: binding,
           subject: %{},
           lifecycle: Lifecycle.new(binding.settings)
         }}
      end)

    caller = Map.fetch!(plan.participants, plan.entry_caller)

    %__MODULE__{
      caller_id: caller.participant_id,
      owners: owners,
      source: Vxpipe.CallEngine.DataRequest.Destination.source(options)
    }
  end

  def admit(
        state,
        %{
          tenant_id: _,
          room_id: _,
          incarnation_id: _,
          source_participant_id: _,
          agent_participant_id: _,
          activation_id: activation,
          tool_call_id: _
        } = ctx
      )
      when is_binary(activation) and byte_size(activation) in 1..256 do
    ledger = state.requests

    with true <-
           ctx.tenant_id == state.tenant_id and ctx.incarnation_id == state.incarnation_id and
             ctx.room_id == state.room_id,
         true <- ctx.source_participant_id == ledger.caller_id,
         true <-
           is_nil(Map.get(ctx, :admit_by)) or
             Vxpipe.CallEngine.Guardrails.Deadline.open?(ctx.admit_by),
         true <-
           is_binary(ctx.tool_call_id) and
             byte_size(ctx.tool_call_id) in 1..512,
         {connection, attachment} when is_reference(attachment) <- ledger.connection,
         true <-
           connection == Map.get(ctx, :connection_id) and attachment == Map.get(ctx, :attachment),
         {:ok, owner} <- Map.fetch(ledger.owners, ctx.agent_participant_id),
         false <- MapSet.member?(ledger.revoked, owner.binding.destination.id) do
      now = System.monotonic_time(:millisecond)

      invocation = {ledger.connection, ctx.activation_id, ctx.tool_call_id}

      case Lifecycle.admit(owner.lifecycle, invocation, now, Map.get(ctx, :retry_event)) do
        {:dispatch, _, _} when ctx.delivery == :overloaded ->
          {{:error, :overloaded}, state}

        {:dispatch, _, _} when ctx.context_complete? == false ->
          {{:error, :caller_context_too_large}, state}

        {:dispatch, _, _} when map_size(ledger.attempts) >= 256 ->
          {{:error, :overloaded}, state}

        {:dispatch, id, next} ->
          register(state, ctx, owner, id, next, now)

        {:reply, status, next} ->
          {status, next} = receipt(status, owner.lifecycle, next, invocation, ctx)
          {{:ok, status}, put_in(state.requests.owners[ctx.agent_participant_id].lifecycle, next)}

        {:error, reason} ->
          {{:error, reason}, state}
      end
    else
      _ -> {{:error, :forbidden}, state}
    end
  end

  def admit(state, _), do: {{:error, :forbidden}, state}

  # A denial or delivery failure can reach the agent before the cooldown
  # ends. A new question then needs a reply, since no timeout will wake it.
  # Replays and active polls must still be silent.
  defp receipt(:pending, %{wait: nil, invocations: seen}, next, invocation, %{
         delivery: mode,
         request_origin: :caller,
         command_id: command
       })
       when mode in [:reserved, :overloaded] and is_binary(command) and
              not is_map_key(seen, invocation) do
    # Multiple tool IDs from one model proposal still get just one answer.
    # Each entry consumes an invocation slot in this bounded lifecycle.
    if MapSet.member?(next.cooldown_replies, command),
      do: {:pending, next},
      else: {:not_waiting, %{next | cooldown_replies: MapSet.put(next.cooldown_replies, command)}}
  end

  defp receipt(status, _, next, _, _), do: {status, next}

  defp register(state, ctx, owner, id, next, now) do
    requested_at = DateTime.utc_now(:microsecond)

    if next.deadline - now > DateTime.diff(~U[9999-12-31 23:59:59Z], requested_at, :millisecond) do
      {{:error, :invalid_timeout}, state}
    else
      reserve(state, ctx, owner, id, next, now, requested_at)
    end
  end

  defp reserve(state, ctx, owner, id, next, now, requested_at) do
    case Vxpipe.CallEngine.DataRequest.Index.register(id) do
      :ok ->
        state = Vxpipe.CallEngine.DataRequest.Decisions.retry(state, owner)
        request = freeze(state, ctx, owner, id, next.deadline, now, requested_at)

        state =
          put_in(state.requests.owners[ctx.agent_participant_id], %{
            owner
            | activation_id: ctx.activation_id,
              lifecycle: next,
              subject: %{}
          })

        state = put_in(state.requests.attempts[id], %{request | variables: nil})
        {{:dispatch, request}, state}

      _ ->
        {{:error, :unavailable}, state}
    end
  end

  defp freeze(state, ctx, owner, id, deadline, now, requested_at) do
    grants = Map.fetch!(state.grants, ctx.agent_participant_id)

    values =
      for {key, section} <- state.sections,
          Map.get(grants, key) in [:read, :read_write],
          into: %{},
          do: {key, %{value: section.value, revision: section.revision}}

    %Attempt{
      id: id,
      tenant_id: state.tenant_id,
      call_id: state.call_id,
      room_id: state.room_id,
      incarnation_id: state.incarnation_id,
      caller_id: state.requests.caller_id,
      connection: state.requests.connection,
      participant_id: ctx.agent_participant_id,
      activation_id: ctx.activation_id,
      participant_key: owner.participant_key,
      retry?: owner.lifecycle.attempts > 0,
      requested_at: requested_at,
      binding: owner.binding,
      deadline: deadline,
      expires_at: DateTime.add(requested_at, deadline - now, :millisecond),
      # Only the exported section revisions survive dispatch. They also bound the reply.
      revisions: Map.new(values, fn {name, section} -> {name, section.revision} end),
      variables: values
    }
  end
end
