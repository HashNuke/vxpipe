defmodule Vxpipe.CallEngine.DataRequest.Lifecycle do
  @moduledoc """
  Participant-owned admission state for one configured tool over a room incarnation.
  The room serializes transitions alongside variable writes. Wall time is used only
  when formatting the external expiry.
  """
  @derive {Inspect, only: [:attempts, :deadline]}
  defstruct [
    :window,
    :limit,
    :id,
    :deadline,
    :success,
    :scheduled,
    :issued_by,
    retry_mode: :agent,
    attempts: 0,
    invocations: %{},
    cooldown_replies: MapSet.new(),
    # A transport failure can end the wait while the application still has
    # time to respond. Silent evidence invalidation does the converse.
    wait: nil,
    pending: false
  ]

  def new(%{timeout_seconds: seconds, retry_limit: retries} = settings) do
    %__MODULE__{
      window: seconds * 1000,
      limit: retries + 1,
      retry_mode: Map.get(settings, :retry_mode, :agent)
    }
  end

  def admit(state, invocation, now, retry_event \\ nil) do
    case Map.fetch(state.invocations, invocation) do
      {:ok, reply} -> {:reply, reply, state}
      :error when map_size(state.invocations) >= 1024 -> {:error, :overloaded}
      :error -> decide(state, invocation, now, retry_event)
    end
  end

  # Only the room can redeem the current timeout. Recheck after the notice
  # and pause, since the caller or evidence could have changed meanwhile.
  defp decide(state, _, _, event)
       when not is_nil(event) and (event != state.scheduled or not is_nil(state.wait)),
       do: {:error, :stale}

  defp decide(state, invocation, now, event) do
    allowed? = authorized?(state.retry_mode, state.attempts == 0, not is_nil(event))

    status =
      decision(
        state.success,
        state.deadline != nil and now < state.deadline,
        allowed? and state.attempts < state.limit
      )

    updated = %{state | invocations: Map.put(state.invocations, invocation, status)}

    if status == :requested do
      id = uuid()

      {:dispatch, id,
       %{
         updated
         | attempts: state.attempts + 1,
           id: id,
           scheduled: nil,
           issued_by: event,
           success: nil,
           deadline: now + state.window,
           wait: :waiting,
           pending: true
       }}
    else
      {:reply, status, updated}
    end
  end

  @doc false
  def authorized?(:automatic, false, false), do: false
  def authorized?(_, _, _), do: true

  def schedule?(life, outcome, same_activation?) do
    eligible?(
      life.retry_mode,
      outcome,
      life.pending,
      same_activation?,
      life.attempts < life.limit
    )
  end

  @doc false
  def eligible?(:automatic, :timeout, true, true, true), do: true
  def eligible?(_, _, _, _, _), do: false

  @doc false
  def decision(true, _, _), do: :succeeded
  def decision(_, true, _), do: :pending
  def decision(_, false, true), do: :requested
  def decision(_, false, false), do: :exhausted

  def settle(state, id, success, now) when is_boolean(success) do
    if settleable?(state.pending, state.id == id, now < state.deadline),
      do: {:ok, %{state | pending: false, wait: :response, success: success}},
      else: {:error, :expired}
  end

  def settle(_, _, _, _), do: {:error, :expired}
  @doc false
  def settleable?(pending, matches, timely), do: pending and matches and timely

  def invalidate(state, notify? \\ true) do
    wait =
      cond do
        notify? -> nil
        state.wait == :response -> :withdrawn
        true -> state.wait
      end

    %{state | pending: false, wait: wait, success: nil, scheduled: nil, issued_by: nil}
  end

  defp uuid do
    <<a::48, _::4, b::12, _::2, c::62>> = :crypto.strong_rand_bytes(16)

    <<p::binary-size(8), q::binary-size(4), r::binary-size(4), s::binary-size(4), t::binary>> =
      Base.encode16(<<a::48, 4::4, b::12, 2::2, c::62>>, case: :lower)

    Enum.join([p, q, r, s, t], "-")
  end
end
