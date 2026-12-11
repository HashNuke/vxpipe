defmodule Vxpipe.CallEngine.Entry.Playback do
  @moduledoc false

  alias Vxpipe.CallEngine.ResolvedCallPlan.OpeningAudio, as: OpeningSource
  alias Vxpipe.CallEngine.Command.AttachConnection
  alias Vxpipe.CallEngine.Entry.CapabilitySupervisor

  alias Vxpipe.CallEngine.OpeningAudio.{
    CachedPlaybackRequest,
    FilePlaybackRequest,
    PlaybackGate,
    Settings,
    TextPreparation
  }

  alias Vxpipe.CallEngine.{
    Error,
    Id,
    ResolvedCallPlan,
    Telemetry,
    TextToSpeechRequest
  }

  @derive {Inspect, only: [:phase, :target_participant_id]}
  @enforce_keys [:participant_id, :phase, :settings, :source, :target_participant_id]
  defstruct @enforce_keys ++
              [
                activation_id: nil,
                target_connection: nil,
                capability: nil,
                gate: nil,
                gate_monitor: nil,
                monitor: nil,
                request: nil,
                started_at: nil,
                worker: nil
              ]

  @type phase :: :open | :awaiting_connection | :preparing | :ready | :playing
  @type request ::
          nil | TextToSpeechRequest.t() | FilePlaybackRequest.t() | CachedPlaybackRequest.t()
  @type t :: %__MODULE__{
          phase: phase(),
          source: nil | OpeningSource.t(),
          participant_id: nil | String.t(),
          target_participant_id: nil | String.t(),
          activation_id: nil | String.t(),
          target_connection: nil | {String.t(), pid(), pid()},
          settings: nil | Settings.t(),
          capability: nil | map(),
          gate: nil | pid(),
          gate_monitor: nil | reference(),
          request: request(),
          started_at: nil | integer(),
          worker: nil | pid(),
          monitor: nil | reference()
        }

  @spec new(ResolvedCallPlan.t(), nil | Settings.t()) :: t()
  def new(
        %ResolvedCallPlan{participants: %{"__entry__" => %{opening: %OpeningSource{}} = entry}} =
          plan,
        settings
      ) do
    caller = Map.fetch!(plan.participants, plan.entry_caller)

    %__MODULE__{
      participant_id: entry.participant_id,
      phase: :awaiting_connection,
      settings: settings,
      source: entry.opening,
      target_participant_id: caller.participant_id
    }
  end

  def new(%ResolvedCallPlan{}, _settings), do: open()

  defp open do
    %__MODULE__{
      participant_id: nil,
      phase: :open,
      settings: nil,
      source: nil,
      target_participant_id: nil
    }
  end

  @spec install_voice(t(), nil | map()) :: t()
  def install_voice(%__MODULE__{} = playback, nil), do: playback

  def install_voice(%__MODULE__{} = playback, %{pid: pid} = binding) when is_pid(pid) do
    %{playback | capability: Map.put(binding, :monitor, Process.monitor(pid))}
  end

  def install_voice(%__MODULE__{} = playback, _binding), do: playback

  @spec capability?(t(), pid()) :: boolean()
  def capability?(%__MODULE__{capability: %{pid: pid}}, pid), do: true
  def capability?(%__MODULE__{}, _pid), do: false

  @spec start(t(), AttachConnection.t(), map(), map(), pid(), String.t()) ::
          {:ok, t()} | {:error, Error.t()}
  def start(
        %__MODULE__{phase: phase} = playback,
        _command,
        _connection,
        _snapshot,
        _owner,
        _activation
      )
      when phase != :awaiting_connection,
      do: {:ok, playback}

  def start(
        %__MODULE__{capability: nil, source: %OpeningSource{type: :text}} = playback,
        _command,
        _connection,
        _snapshot,
        _owner,
        _activation
      ),
      do: {:ok, playback}

  def start(playback, command, connection, snapshot, owner, activation_id)
      when command.participant_id == playback.target_participant_id and
             is_pid(connection.output_sink) and is_pid(owner) and is_binary(activation_id) do
    options = [
      owner: owner,
      target_participant_id: playback.target_participant_id,
      output_sink: connection.output_sink,
      connection_id: command.connection_id
    ]

    with {:ok, gate} <- CapabilitySupervisor.start_opening_audio_gate(activation_id, options),
         {:ok, playback} <-
           start_playback(
             %{
               playback
               | activation_id: activation_id,
                 target_connection:
                   {command.connection_id, connection.pid, connection.output_sink}
             },
             command,
             %{connection | output_sink: gate},
             snapshot,
             owner,
             activation_id
           ) do
      {:ok, %{playback | gate: gate, gate_monitor: Process.monitor(gate), phase: :preparing}}
    else
      _failed -> {:error, unavailable()}
    end
  end

  def start(playback, _command, _connection, _snapshot, _owner, _activation), do: {:ok, playback}

  def ready(%__MODULE__{gate: gate, phase: :preparing} = playback, gate),
    do: %{playback | phase: :ready}

  def ready(playback, _gate), do: playback

  def release(%__MODULE__{gate: gate, phase: :ready} = playback) do
    case PlaybackGate.release(gate) do
      :ok -> {:ok, %{playback | phase: :playing}}
      _failed -> {:error, unavailable()}
    end
  catch
    :exit, _reason -> {:error, unavailable()}
  end

  defp start_playback(
         %__MODULE__{
           participant_id: participant_id,
           capability: %{asset_cache_identity: cache_identity, pid: capability},
           phase: :awaiting_connection,
           settings: %Settings{},
           source: %OpeningSource{type: :text, text: text}
         } = playback,
         %AttachConnection{} = command,
         %{output_sink: output_sink},
         snapshot,
         owner,
         activation_id
       )
       when is_pid(output_sink) and is_pid(capability) and is_pid(owner) and is_binary(text) and
              is_map(cache_identity) and is_binary(activation_id) do
    options = [
      text: text,
      command: command,
      output_sink: output_sink,
      capability: capability,
      cache_identity: cache_identity,
      snapshot: snapshot,
      participant_id: participant_id,
      owner: owner,
      activation_id: activation_id,
      settings: playback.settings
    ]

    started_at = Telemetry.started_at()

    case TextPreparation.start(options) do
      {:ok, request, nil} ->
        {:ok, %{playback | phase: :playing, request: request, started_at: started_at}}

      {:ok, request, worker} when is_pid(worker) ->
        {:ok,
         %{
           playback
           | monitor: Process.monitor(worker),
             phase: :playing,
             request: request,
             started_at: started_at,
             worker: worker
         }}

      {:error, :unavailable} ->
        Telemetry.opening_audio_stop(started_at, :text, :failed)
        {:error, unavailable()}
    end
  end

  defp start_playback(
         %__MODULE__{
           participant_id: participant_id,
           phase: :awaiting_connection,
           settings: %Settings{} = settings,
           source: %OpeningSource{type: :file_url, url: url}
         } = playback,
         %AttachConnection{} = command,
         %{output_sink: output_sink},
         snapshot,
         owner,
         activation_id
       )
       when is_pid(output_sink) and is_pid(owner) and is_binary(url) and is_binary(activation_id) do
    request = %FilePlaybackRequest{
      tenant_id: snapshot.tenant_id,
      room_id: snapshot.room_id,
      incarnation_id: snapshot.incarnation_id,
      participant_id: participant_id,
      connection_id: command.connection_id,
      command_id: Id.generate(:command),
      correlation_id: Id.generate(:turn),
      url: url,
      output_sink: output_sink
    }

    started_at = Telemetry.started_at()

    case CapabilitySupervisor.start_opening_audio(activation_id, owner, request, settings) do
      {:ok, worker} ->
        {:ok,
         %{
           playback
           | monitor: Process.monitor(worker),
             phase: :playing,
             request: request,
             started_at: started_at,
             worker: worker
         }}

      {:error, _reason} ->
        Telemetry.opening_audio_stop(started_at, :file_url, :failed)
        {:error, unavailable()}
    end
  end

  def text_completed?(
        %__MODULE__{phase: :playing, request: expected, capability: %{pid: voice}},
        voice,
        %TextToSpeechRequest{purpose: :opening_audio} = request,
        :completed
      ),
      do: matching_text_request?(expected, request)

  def text_completed?(_playback, _voice, _request, _status), do: false

  def asset_completed?(
        %__MODULE__{phase: :playing, request: expected, worker: worker},
        worker,
        request,
        :completed
      ),
      do: matching_asset_request?(expected, request)

  def asset_completed?(_playback, _worker, _request, _status), do: false

  @spec asset_failure?(t(), pid(), FilePlaybackRequest.t() | CachedPlaybackRequest.t()) ::
          boolean()
  def asset_failure?(
        %__MODULE__{request: expected, worker: worker},
        worker,
        request
      ) do
    matching_asset_request?(expected, request)
  end

  def asset_failure?(%__MODULE__{}, _worker, _request), do: false

  @spec worker_monitor?(t(), reference()) :: boolean()
  def worker_monitor?(%__MODULE__{capability: %{monitor: monitor}}, monitor)
      when is_reference(monitor),
      do: true

  def worker_monitor?(%__MODULE__{gate_monitor: monitor}, monitor)
      when is_reference(monitor),
      do: true

  def worker_monitor?(%__MODULE__{monitor: monitor}, monitor)
      when is_reference(monitor),
      do: true

  def worker_monitor?(%__MODULE__{}, _monitor), do: false

  @spec failed(t()) :: :ok
  def failed(%__MODULE__{
        source: %OpeningSource{type: source},
        started_at: started_at
      })
      when source in [:file_url, :text] and is_integer(started_at) do
    Telemetry.opening_audio_stop(started_at, source, :failed)
  end

  def failed(%__MODULE__{}), do: :ok

  defp matching_text_request?(%TextToSpeechRequest{} = expected, request) do
    expected.correlation_id == request.correlation_id and
      expected.connection_id == request.connection_id and
      expected.output_sink == request.output_sink
  end

  defp matching_text_request?(_expected, _request), do: false

  defp matching_file_request?(%FilePlaybackRequest{} = expected, request) do
    expected.correlation_id == request.correlation_id and
      expected.connection_id == request.connection_id and
      expected.output_sink == request.output_sink
  end

  defp matching_asset_request?(
         %FilePlaybackRequest{} = expected,
         %FilePlaybackRequest{} = request
       ),
       do: matching_file_request?(expected, request)

  defp matching_asset_request?(
         %CachedPlaybackRequest{} = expected,
         %CachedPlaybackRequest{} = request
       ) do
    expected.correlation_id == request.correlation_id and
      expected.connection_id == request.connection_id and
      expected.output_sink == request.output_sink
  end

  defp matching_asset_request?(_expected, _request), do: false

  def complete(
        %__MODULE__{source: %OpeningSource{type: source}, started_at: started_at} = playback
      ) do
    Telemetry.opening_audio_stop(started_at, source, :completed)
    if playback.monitor, do: Process.demonitor(playback.monitor, [:flush])
    Process.demonitor(playback.gate_monitor, [:flush])
    CapabilitySupervisor.stop_worker(playback.activation_id, playback.gate)

    %{
      playback
      | gate: nil,
        gate_monitor: nil,
        monitor: nil,
        phase: :open,
        request: nil,
        started_at: nil,
        worker: nil
    }
  end

  defp unavailable do
    Error.new(
      :opening_audio_unavailable,
      "The configured opening audio could not be played.",
      retryable: true
    )
  end
end
