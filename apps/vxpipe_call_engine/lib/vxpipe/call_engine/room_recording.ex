defmodule Vxpipe.CallEngine.RoomRecording do
  @moduledoc false

  use GenServer

  @behaviour Vxpipe.CallEngine.Readiness.Adapter

  alias Vxpipe.CallEngine.Readiness.Resource
  alias Vxpipe.CallEngine.MediaPolicy.Snapshot
  alias Vxpipe.CallEngine.ProcessNames
  alias Vxpipe.CallEngine.RoomMixer

  alias Vxpipe.CallEngine.RoomRecording.{
    Configuration,
    PolicyPreparation,
    Preparation,
    Readiness,
    State,
    Streams
  }

  @call_timeout 1_000
  @finish_timeout 500

  def start_link(options),
    do: GenServer.start_link(__MODULE__, options, Keyword.take(options, [:name]))

  def ref(incarnation_id),
    do: Vxpipe.CallEngine.ProcessNames.name({:room_recording, incarnation_id})

  def whereis(incarnation_id), do: GenServer.whereis(ref(incarnation_id))

  def child_spec(options) do
    %{
      id: {__MODULE__, Keyword.fetch!(options, :incarnation_id)},
      start: {__MODULE__, :start_link, [options]},
      restart: :temporary,
      shutdown: 5_000
    }
  end

  @spec stats(GenServer.server()) :: map() | {:error, :unavailable}
  def stats(recording), do: safe_call(recording, :stats)

  @doc false
  def finish(incarnation, cutoff_ms) do
    GenServer.call(ref(incarnation), {:finish, cutoff_ms}, @finish_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @impl Vxpipe.CallEngine.Readiness.Adapter
  defdelegate readiness(recording), to: Readiness

  @impl Vxpipe.CallEngine.Readiness.Adapter
  def readiness_binding(%{instance: recording, binding: {_id, :prepared_policy, token}}),
    do: Readiness.prepared_readiness(recording, token)

  def readiness_binding(%{instance: recording}), do: readiness(recording)

  def prepare_policy(recording, candidate, tracks, options),
    do: PolicyPreparation.request(recording, candidate, tracks, options)

  def discard_policy(recording, token), do: safe_call(recording, {:discard_policy, token})

  @doc "Returns the recorder and its required local writers/subscriptions for lifecycle monitoring."
  defdelegate readiness_resources(recording), to: Readiness, as: :resources

  @doc "Prepares the complete demanded recording track set under the installed recording interval."
  def prepare_tracks(recording, tracks, interval) do
    safe_call(recording, {:prepare_tracks, tracks, interval})
  end

  # Post this before the authority releases the new connection. A slow writer
  # must not stall attachment, detachment or delivery of the room's deadline.
  @doc false
  def input_connection(incarnation, token, action, participant, connection)
      when is_reference(token) and action in [:attach, :detach] do
    GenServer.cast(
      ref(incarnation),
      {:input_connection, self(), token, action, participant, connection}
    )
  end

  @impl true
  def init(options) do
    with {:ok, configuration} <- Configuration.new(options),
         {:ok, format} <- RoomMixer.ingress_configuration(configuration.mixer),
         {:ok, streams} <- Streams.open(configuration, format, self()) do
      {:ok,
       %State{
         configuration: configuration,
         format: format,
         readiness_resource: Resource.new(:recording, :room, __MODULE__, configuration),
         mixer_monitor: Process.monitor(configuration.mixer),
         streams: streams,
         accepted_chunks: 0,
         rejected_chunks: 0
       }}
    else
      {:error, reason} -> {:stop, reason}
      _invalid -> {:stop, :invalid_room_recording_options}
    end
  end

  @impl true
  def handle_call(:readiness_binding, _from, state) do
    {:reply, {:ok, PolicyPreparation.current_binding(state)}, state}
  end

  def handle_call(:preparation_configuration, _from, state),
    do: {:reply, {:ok, state.configuration}, state}

  def handle_call({:prepared_readiness_binding, token}, _from, state),
    do: {:reply, PolicyPreparation.binding(state, token), state}

  def handle_call(
        {:confirm_prepared_recording, token, binding, resource, status, dependencies},
        _from,
        state
      ) do
    case PolicyPreparation.confirm(state, token, binding, resource, status, dependencies) do
      {:ok, state} -> {:reply, :ok, state}
      error -> {:reply, error, state}
    end
  end

  def handle_call({:prepare_policy, candidate, tracks, subscriptions, options}, _from, state) do
    case PolicyPreparation.begin(state, candidate, tracks, subscriptions, options) do
      {:ok, token, state} -> {:reply, {:ok, token}, state}
      error -> {:reply, error, state}
    end
  end

  def handle_call({:discard_policy, token}, _from, state) do
    case PolicyPreparation.discard(state, token) do
      {:ok, state} -> {:reply, :ok, state}
      error -> {:reply, error, state}
    end
  end

  def handle_call({:vxpipe_apply_media_policy, snapshot}, _from, state) do
    with {:ok, snapshot} <- Snapshot.prepare(snapshot, state.policy),
         {:ok, state} <- PolicyPreparation.install(state, snapshot) do
      {:reply, :ok, %{state | policy: snapshot}}
    else
      error -> {:reply, error, state}
    end
  end

  def handle_call({:prepare_tracks, tracks, interval}, _from, %{pending_policy: pending} = state)
      when is_nil(pending) or pending.failed? do
    case Preparation.prepare(state, tracks, interval) do
      {:ok, state} -> {:reply, :ok, state}
      {:error, reason, state} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:prepare_tracks, _tracks, _interval}, _from, state),
    do: {:reply, {:error, :preparation_conflict}, state}

  def handle_call({:finish, cutoff_ms}, {caller, _}, state) do
    cond do
      not room_authority?(state, caller) ->
        {:reply, {:error, :not_room_authority}, state}

      state.finished? ->
        {:reply, :ok, state}

      true ->
        finish_streams(state, cutoff_ms)
    end
  end

  def handle_call(:stats, _from, state) do
    stats = %{
      accepted_chunks: state.accepted_chunks,
      rejected_chunks: state.rejected_chunks,
      streams: Streams.count(state.streams)
    }

    {:reply, stats, state}
  end

  @impl true
  def handle_cast({:input_connection, caller, token, action, participant, connection}, state) do
    if not state.finished? and token == state.configuration.recording_token and
         room_authority?(state, caller) do
      {:noreply, Preparation.input_connection(state, action, participant, connection)}
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_info({:vxpipe_room_audio_available, _, _}, %{finished?: true} = state),
    do: {:noreply, state}

  def handle_info(
        {:vxpipe_room_audio_available, mixer, id},
        %{configuration: %{mixer: mixer}} = state
      ) do
    case Map.fetch(state.streams, id) do
      {:ok, stream_state} -> pull_stream(state, id, stream_state)
      :error -> {:noreply, state}
    end
  end

  def handle_info({:recording_policy_expired, token}, %{pending_policy: %{token: token}} = state),
    do: {:noreply, PolicyPreparation.fail(state)}

  def handle_info(
        {:DOWN, monitor, :process, mixer, reason},
        %{configuration: %{mixer: mixer}, mixer_monitor: monitor} = state
      ) do
    {:stop, {:shutdown, {:room_mixer_unavailable, reason}}, state}
  end

  def handle_info({:DOWN, monitor, :process, _pid, _reason}, %{pending_policy: pending} = state)
      when not is_nil(pending) do
    if monitor == pending.monitor or Map.has_key?(pending.monitors, monitor),
      do: {:noreply, PolicyPreparation.fail(state)},
      else: {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp room_authority?(state, caller) do
    identity = state.configuration.identity
    ProcessNames.whereis({identity.tenant_id, identity.room_id}) == caller
  end

  defp finish_streams(state, cutoff_ms) do
    config = state.configuration
    state = %{state | finished?: true}

    case RoomMixer.recording_tail(config.mixer, config.recording_token, cutoff_ms) do
      {:ok, tail} ->
        state =
          Enum.reduce(state.streams, state, fn {id, stream}, state ->
            frames = Map.get(tail, id, [])
            result = Streams.offer_frames(frames, stream, state)
            store_result(state, id, result)
          end)

        {:reply, :ok, state}

      {:error, _reason} = error ->
        {:reply, error, state}
    end
  end

  defp pull_stream(state, id, stream_state) do
    case Streams.pull(stream_state, state) do
      {:ok, stream_state, accepted, rejected} ->
        {:noreply, store_result(state, id, {stream_state, accepted, rejected})}

      {:error, _reason} ->
        {:stop, {:shutdown, :recording_subscription_unavailable}, state}
    end
  end

  defp store_result(state, id, {stream, accepted, rejected}) do
    %{
      state
      | streams: Map.put(state.streams, id, stream),
        accepted_chunks: state.accepted_chunks + accepted,
        rejected_chunks: state.rejected_chunks + rejected
    }
  end

  defp safe_call(server, message) do
    try do
      GenServer.call(server, message, @call_timeout)
    catch
      :exit, _reason -> {:error, :unavailable}
    end
  end
end
