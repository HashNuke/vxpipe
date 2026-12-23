defmodule Vxpipe.CallEngine.RoomAuthority.Entry do
  @moduledoc "Owns the internal participant run from opening startup through input release."

  use GenServer

  alias Vxpipe.CallEngine.Entry.{OpeningVoice, Playback}
  alias Vxpipe.CallEngine.MediaPolicy.Authority
  alias Vxpipe.CallEngine.{CallLifecycle, EntryHandoff, Id, RoomParticipantSupervisor}
  alias Vxpipe.CallEngine.Archive.Recorder
  alias Vxpipe.CallEngine.Participant.Snapshot
  alias Vxpipe.CallEngine.ResolvedCallPlan.Participant

  alias Vxpipe.CallEngine.RoomAuthority.{
    EndCall,
    FirstMessage,
    ParticipantLifecycle,
    ParticipantTransfer,
    StartupReadiness
  }

  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Request

  @enforce_keys [:binding, :monitor]
  defstruct @enforce_keys ++ [backup: nil, timer: nil, playback: nil, voice_preparation: nil]

  @type t :: %__MODULE__{
          binding: {Participant.t(), String.t(), pid()},
          backup: term(),
          monitor: reference(),
          playback: Playback.t() | nil,
          voice_preparation: map() | nil,
          timer: reference() | nil
        }

  def start_link({participant_id, activation_id}) do
    GenServer.start_link(__MODULE__, {participant_id, activation_id}, name: via(activation_id))
  end

  @impl true
  def init(identity), do: {:ok, identity}

  def start(plan, options, deadline, state) do
    entry = Map.fetch!(plan.participants, "__entry__")

    if plan.phone_handler || entry.opening || entry.keypad_actions != [] ||
         Map.fetch!(plan.participants, plan.entry_receiver).kind == :agent do
      start_run(plan, options, deadline, state)
    else
      {:ok, state}
    end
  end

  defp start_run(plan, options, deadline, state) do
    entry = Map.fetch!(plan.participants, "__entry__")
    id = entry.participant_id
    activation = Id.generate(:activation)

    snapshot = %Snapshot{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: state.snapshot.incarnation_id,
      participant_id: id,
      role: :entry,
      state: :joined,
      created_by_actor_id: plan.actor_id,
      created_by_command_id: Id.generate(:command)
    }

    with {:ok, supervisor, ^snapshot} <-
           RoomParticipantSupervisor.start_entry(snapshot, activation),
         owner when is_pid(owner) <- GenServer.whereis(supervisor),
         pid when is_pid(pid) <- GenServer.whereis(via(activation)),
         {:ok, _snapshot} <- Authority.admit(state.media_policy_authority, id),
         {:ok, preparation} <- OpeningVoice.prepare(entry, activation, plan, options, deadline) do
      recorder =
        state.archive_recorder
        |> Recorder.bind_participant_activation(id, activation)
        |> Recorder.participant_joined(snapshot)

      {:ok,
       %{
         state
         | entry_run: %__MODULE__{
             binding: {entry, activation, pid},
             playback: Playback.new(plan, Keyword.fetch!(options, :opening_audio)),
             voice_preparation: preparation,
             monitor: Process.monitor(owner)
           },
           participant_supervisors: Map.put(state.participant_supervisors, id, supervisor),
           archive_recorder: recorder
       }}
    else
      _unavailable -> {:error, :entry_start_failed}
    end
  end

  def opening_phase(%{entry_run: %{playback: %{phase: phase}}}), do: phase
  def opening_phase(_state), do: :open

  def admission(state), do: if(opening_phase(state) == :open, do: :open, else: :opening_audio)

  def start_opening(
        %{entry_run: %{binding: {_, activation, _}, playback: playback}} = state,
        command,
        connection
      ) do
    with {:ok, updated} <-
           Playback.start(playback, command, connection, state.snapshot, self(), activation) do
      {:ok, put_in(state.entry_run.playback, updated)}
    end
  end

  def start_opening(state, _command, _connection), do: {:ok, state}

  def current_opening_target(%{entry_run: %{playback: playback}} = state) do
    {id, pid, sink} = playback.target_connection

    with %{pid: ^pid, output_sink: ^sink} = connection <- Map.get(state.connections, id),
         policy = Authority.snapshot(state.media_policy_authority),
         true <- MapSet.member?(policy.present_participant_ids, playback.target_participant_id) do
      {:ok, connection}
    else
      _unavailable -> {:error, :opening_audio_unavailable}
    end
  end

  def release_opening(state) do
    with {:ok, updated} <- Playback.release(state.entry_run.playback) do
      {:ok, put_in(state.entry_run.playback, updated)}
    end
  end

  def opening_prepared(
        %{
          entry_run: %{
            binding: {_, activation, _},
            voice_preparation: %{token: token, monitor: monitor}
          }
        } = state,
        activation,
        token,
        result
      ) do
    Process.demonitor(monitor, [:flush])

    case result do
      {:ok, voice} ->
        entry = %{
          state.entry_run
          | voice_preparation: nil,
            playback: Playback.install_voice(state.entry_run.playback, voice)
        }

        StartupReadiness.reply(
          StartupReadiness.opening_changed(%{state | entry_run: entry}),
          state
        )

      _failed ->
        opening_failed(state)
    end
  end

  def opening_prepared(state, _activation, _token, _result), do: {:noreply, state}

  def first_frame(
        %{entry_run: %{playback: %{phase: :preparing, gate: gate} = playback}} = state,
        gate
      ) do
    updated = put_in(state.entry_run.playback, Playback.ready(playback, gate))
    StartupReadiness.reply(StartupReadiness.opening_changed(updated), state)
  end

  def first_frame(state, _stale_gate), do: {:noreply, state}

  def text_playout(%{entry_run: %{playback: playback}} = state, voice, request, status) do
    playout_result(Playback.text_completed?(playback, voice, request, status), state)
  end

  def text_playout(state, _voice, _request, _status), do: {:noreply, state}

  def asset_playout(%{entry_run: %{playback: playback}} = state, worker, request, status) do
    playout_result(Playback.asset_completed?(playback, worker, request, status), state)
  end

  def asset_playout(state, _worker, _request, _status), do: {:noreply, state}

  defp playout_result(true, state) do
    case current_opening_target(state) do
      {:ok, _connection} ->
        updated = update_in(state.entry_run.playback, &Playback.complete/1)
        StartupReadiness.reply(StartupReadiness.opening_changed(updated), state)

      {:error, _unavailable} ->
        opening_failed(state)
    end
  end

  defp playout_result(false, state), do: {:noreply, state}

  def asset_failed(%{entry_run: %{playback: playback}} = state, worker, request) do
    if Playback.asset_failure?(playback, worker, request),
      do: opening_failed(state),
      else: {:noreply, state}
  end

  def asset_failed(state, _worker, _request), do: {:noreply, state}

  def opening_failed(state) do
    Playback.failed(state.entry_run.playback)
    StartupReadiness.failed(state, :opening_audio_unavailable)
    {:stop, :opening_audio_unavailable, state}
  end

  def voice?(%{entry_run: %{playback: playback}}, pid), do: Playback.capability?(playback, pid)
  def voice?(_state, _pid), do: false

  def worker_down?(%{entry_run: %{voice_preparation: %{monitor: monitor}}}, monitor), do: true

  def worker_down?(%{entry_run: %{playback: playback}}, monitor),
    do: Playback.worker_monitor?(playback, monitor)

  def worker_down?(_state, _monitor), do: false

  def startup_prepared(%{entry_run: %{binding: {entry, activation, _}, timer: nil}} = state)
      when entry.keypad_actions != [] do
    with {:ok, deadline} <-
           CallLifecycle.allow_entry_wait(state.call_lifecycle, entry.wait_for_key_ms) do
      timer =
        Process.send_after(self(), {:entry_key_wait_elapsed, activation}, entry.wait_for_key_ms)

      {:ok,
       %{
         state
         | entry_run: %{state.entry_run | timer: timer},
           startup: %{state.startup | deadline_ms: deadline, status: :waiting_for_key}
       }}
    else
      # A terminal lifecycle notification is already en route.
      {:error, :unavailable} -> {:ok, state}
    end
  end

  def startup_prepared(%{entry_run: %{timer: timer}} = state) when is_reference(timer),
    do: {:ok, state}

  def startup_prepared(state), do: handoff(state, :opening_completed)

  def elapsed(activation, %{entry_run: %{binding: {entry, activation, _}, timer: timer}} = state)
      when is_reference(timer) do
    state = %{state | entry_run: %{state.entry_run | timer: nil}}

    case entry.on_no_key do
      :hangup -> EndCall.no_key_pressed(state)
      :handoff -> StartupReadiness.reply(handoff(state, :key_wait_elapsed), state)
    end
  end

  def elapsed(_activation, state), do: {:noreply, state}

  def transfer_started(%{entry_run: %__MODULE__{}} = state) do
    state = state |> cancel_wait() |> StartupReadiness.discard_setup()
    state = %{state | startup: %{state.startup | status: :handing_off}}
    plan = state.participant_transfer_runtime.plan
    fallback = Map.fetch!(plan.participants, plan.entry_receiver)

    # A mapped transfer replaces the directly bound human as well as Entry.
    if fallback.kind == :human and is_nil(plan.phone_handler) do
      ParticipantLifecycle.retire(fallback.participant_id, state)
    else
      state
    end
  end

  def transfer_started(state), do: state

  defp cancel_wait(%{entry_run: %{timer: timer}} = state) when is_reference(timer) do
    Process.cancel_timer(timer)
    %{state | entry_run: %{state.entry_run | timer: nil}}
  end

  defp cancel_wait(state), do: state

  defp handoff(state, reason) do
    plan = state.participant_transfer_runtime.plan

    case Map.fetch!(plan.participants, plan.entry_receiver) do
      %{kind: :human, connection: %{mode: :dial}} = receiver ->
        transfer(state, receiver, reason)

      %{kind: :agent} = receiver ->
        transfer(state, receiver, reason)

      %{kind: :human, participant_id: id} ->
        if MapSet.member?(state.participant_ids, id) do
          direct_handoff(state)
        else
          StartupReadiness.failed(state, :entry_start_failed)
          {:ok, state}
        end
    end
  end

  defp direct_handoff(%{entry_run: nil} = state),
    do: state |> StartupReadiness.release() |> FirstMessage.start()

  defp direct_handoff(state) do
    state = finish(state)
    # Leaving Entry changes media policy. Rebuild the human's routes and recording tracks.
    startup = %{state.startup | resources_ready?: false, ready_graph: nil, status: :prepared}
    StartupReadiness.ready(%{state | startup: startup})
  end

  defp transfer(state, target, reason) do
    plan = state.participant_transfer_runtime.plan
    {entry, activation, capability} = state.entry_run.binding
    caller = Map.fetch!(plan.participants, plan.entry_caller)

    connection_id =
      Enum.find_value(state.connections, fn {id, connection} ->
        if connection.participant_id == caller.participant_id and connection.admission == :main,
          do: id
      end)

    request = %Request{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: state.snapshot.incarnation_id,
      source_flow_key: entry.flow_key,
      source_participant_id: entry.participant_id,
      source_activation_id: activation,
      source_capability: capability,
      caller_participant_id: caller.participant_id,
      connection_id: connection_id,
      attachment:
        Vxpipe.CallEngine.DataRequest.Access.caller_attachment(
          state.connections,
          caller.participant_id
        ),
      command_id: Id.generate(:command),
      correlation_id: Id.generate(:turn),
      tool_call_id: nil,
      destination_flow_key: target.flow_key,
      destination_participant_id: target.participant_id,
      request_origin: :entry,
      reason: nil,
      trigger: %EntryHandoff{
        attempt: if(plan.phone_handler, do: make_ref()),
        activation_id: activation,
        reason: reason
      }
    }

    case ParticipantTransfer.begin(request, nil, state) do
      {:noreply, state} ->
        {:ok, transfer_started(state)}

      {:reply, {:error, _reason}, state} ->
        StartupReadiness.failed(state, :entry_start_failed)
        {:ok, state}
    end
  end

  defp finish(state) do
    %{binding: {entry, _, _}} = state.entry_run
    id = entry.participant_id
    {:ok, _snapshot} = Authority.leave(state.media_policy_authority, id)
    supervisor = Map.fetch!(state.participant_supervisors, id)

    state
    |> ParticipantLifecycle.release_and_retire(id, supervisor)
    |> release()
  end

  def release(state) do
    state = cancel_wait(state)
    %{binding: {entry, _, _}, monitor: monitor} = state.entry_run
    id = entry.participant_id
    Process.demonitor(monitor, [:flush])

    %{
      state
      | entry_run: nil,
        committed_departures: MapSet.delete(state.committed_departures, id),
        participant_supervisors: Map.delete(state.participant_supervisors, id),
        archive_recorder: Recorder.participant_left(state.archive_recorder, id, :normal)
    }
  end

  defp via(activation),
    do: Vxpipe.CallEngine.ProcessNames.name({:entry_run, activation})
end
