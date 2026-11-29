defmodule Vxpipe.Providers.Inworld.STTSession do
  @moduledoc false
  use GenServer
  @behaviour Vxpipe.CallEngine.Speech.STTProvider
  alias Vxpipe.CallEngine.Speech.{Channel, Descriptor, Event, SessionTree, STTProvider}
  alias Vxpipe.Providers.Inworld.{STT, STTSocket}
  @setup_timeout 15_000
  @drain_timeout 15_000

  @derive {Inspect, only: [:ready?, :finishing?, :finished?]}
  defstruct [
    :channel,
    :socket_supervisor,
    :config,
    :wire,
    :wire_monitor,
    :wire_module,
    :wire_options,
    :setup_timer,
    :drain_timer,
    turn: nil,
    manual_final_pending?: false,
    audio_since_boundary?: false,
    ready?: false,
    finishing?: false,
    finished?: false
  ]

  @impl true
  defdelegate models(), to: Vxpipe.Providers.Inworld.STT

  @impl true
  def configure(options) do
    with {:ok, public} <- STT.public_options(options) do
      Descriptor.new(
        kind: :stt,
        settings: public,
        format: %{
          encoding: :linear16,
          container: :raw,
          sample_rate: 16_000,
          channels: 1,
          byte_order: :little,
          signed?: true
        },
        usage_identity: %{provider: :inworld, model: public.model, provenance: :locally_measured},
        readiness: :initialized,
        endpointing:
          if(public.turn_detection == :manual, do: :local_gap, else: :provider_semantic),
        speech_start?: true,
        turn_finalize?: public.turn_detection == :manual,
        finite_input?: true
      )
    end
  end

  @impl true
  def start_link(options), do: STTProvider.start_link(__MODULE__, options)
  @impl true
  def push_audio(pid, audio), do: GenServer.call(pid, {:push_audio, audio}, 5_000)
  @impl true
  def input_activity(pid, :ended), do: GenServer.call(pid, :end_turn, 5_000)
  @impl true
  def finish_input(pid), do: GenServer.call(pid, :finish_input, 5_000)
  @impl true
  def close(pid) do
    GenServer.call(pid, :close, 5_000)
  catch
    :exit, {:noproc, _call} -> :ok
    :exit, {:normal, _call} -> :ok
  end

  @impl true
  def init(options) do
    allocation = Keyword.fetch!(options, :allocation)
    private = Keyword.fetch!(options, :private)
    config = Keyword.fetch!(private, :config)
    channel = options |> Keyword.fetch!(:channel) |> GenServer.whereis()
    wire_module = Keyword.get(private, :wire_module, STTSocket)
    wire_options = Keyword.get(private, :wire_options, [])

    with %STT{} <- config,
         {:ok, descriptor} <-
           configure(STT.settings(config)),
         true <- descriptor == Keyword.fetch!(options, :descriptor),
         true <- is_atom(wire_module) and Keyword.keyword?(wire_options),
         :ok <- Channel.bind(channel) do
      {:ok,
       %__MODULE__{
         channel: channel,
         config: config,
         wire_module: wire_module,
         wire_options: wire_options,
         socket_supervisor: SessionTree.providers(allocation)
       }, {:continue, :connect}}
    else
      _invalid -> {:stop, :initialization_failed}
    end
  end

  @impl true
  def handle_continue(:connect, state) do
    options = [
      owner: self(),
      connection: STT.connection_options(state.config),
      transport_options: state.wire_options
    ]

    case DynamicSupervisor.start_child(state.socket_supervisor, %{
           id: state.wire_module,
           start: {state.wire_module, :start_link, [options]},
           restart: :temporary,
           shutdown: :brutal_kill
         }) do
      {:ok, wire} ->
        {:noreply,
         %{
           state
           | wire: wire,
             wire_monitor: Process.monitor(wire),
             setup_timer: Process.send_after(self(), :setup_timeout, @setup_timeout)
         }}

      _failure ->
        {:stop, {:shutdown, :session_failed}, state}
    end
  end

  @impl true
  def handle_call(
        {:push_audio, audio},
        _from,
        %{ready?: true, finishing?: false, finished?: false} = state
      ) do
    with :ok <- STT.validate_audio(audio),
         :ok <- wire_call(state, :send_audio, [audio]) do
      {:reply, :ok, %{state | audio_since_boundary?: true}}
    else
      _failure -> {:stop, {:shutdown, :session_failed}, {:error, :session_failed}, state}
    end
  end

  def handle_call({:push_audio, _audio}, _from, state),
    do: {:reply, {:error, :session_failed}, state}

  def handle_call(
        :end_turn,
        _from,
        %{ready?: true, finishing?: false, finished?: false, config: %{turn_detection: :manual}} =
          state
      ) do
    case state.audio_since_boundary? && wire_call(state, :end_turn, []) do
      result when result in [false, :ok] ->
        {:reply, :ok,
         %{
           state
           | audio_since_boundary?: false,
             manual_final_pending?: state.manual_final_pending? or state.audio_since_boundary?
         }}

      _ ->
        {:stop, {:shutdown, :session_failed}, {:error, :session_failed}, state}
    end
  end

  def handle_call(:end_turn, _from, state), do: {:reply, {:error, :unsupported}, state}

  def handle_call(:finish_input, _from, %{finishing?: true} = state), do: {:reply, :ok, state}
  def handle_call(:finish_input, _from, %{finished?: true} = state), do: {:reply, :ok, state}

  def handle_call(:finish_input, _from, %{ready?: true} = state) do
    case wire_call(state, :finish_input, []) do
      :ok ->
        {:reply, :ok,
         %{
           state
           | finishing?: true,
             drain_timer: Process.send_after(self(), :drain_timeout, @drain_timeout)
         }}

      _failure ->
        {:stop, {:shutdown, :session_failed}, {:error, :session_failed}, state}
    end
  end

  def handle_call(:finish_input, _from, state), do: {:reply, {:error, :session_failed}, state}

  def handle_call(:close, _from, state) do
    if state.wire, do: DynamicSupervisor.terminate_child(state.socket_supervisor, state.wire)
    {:stop, :normal, :ok, state}
  end

  @impl true
  def handle_info({:vxpipe_socket_connected, wire}, %{wire: wire, ready?: false} = state) do
    with :ok <- wire_call(state, :configure, [state.config]),
         :ok <- emit(state, :ready, readiness: :initialized) do
      Process.cancel_timer(state.setup_timer)
      {:noreply, %{state | ready?: true, setup_timer: nil}}
    else
      _ -> {:stop, {:shutdown, :session_failed}, state}
    end
  end

  def handle_info(
        {:vxpipe_stt_transport, wire, {:message, payload}},
        %{wire: wire, ready?: true} = state
      ) do
    with {:ok, event} <- STT.decode(payload), {:ok, state} <- advance(state, event) do
      {:noreply, state}
    else
      _ -> {:stop, {:shutdown, :session_failed}, state}
    end
  end

  def handle_info(
        {:vxpipe_stt_transport, wire, {:peer_closed, :normal_or_no_status}},
        %{wire: wire, finishing?: true} = state
      ) do
    case complete_input(state) do
      {:ok, state} -> {:noreply, state}
      :error -> {:stop, {:shutdown, :session_failed}, state}
    end
  end

  def handle_info({:vxpipe_stt_transport, wire, {_closed, _reason}}, %{wire: wire} = state),
    do: {:stop, {:shutdown, :session_failed}, state}

  def handle_info(
        {:DOWN, monitor, :process, wire, _reason},
        %{wire_monitor: monitor, wire: wire} = state
      ),
      do: {:stop, {:shutdown, :session_failed}, state}

  def handle_info(:setup_timeout, %{ready?: false} = state),
    do: {:stop, {:shutdown, :session_failed}, state}

  def handle_info(:drain_timeout, %{finishing?: true} = state),
    do: {:stop, {:shutdown, :session_failed}, state}

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def format_status(status) do
    status
    |> Map.put(:state, :inworld_stt)
    |> Map.put(:message, :redacted)
    |> Map.put(:reason, :redacted)
    |> Map.put(:log, [])
  end

  defp complete_input(%{turn: nil, manual_final_pending?: false} = state) do
    with :ok <- Event.emit(state.channel, :input_finished) do
      Process.cancel_timer(state.drain_timer)
      Process.demonitor(state.wire_monitor, [:flush])
      DynamicSupervisor.terminate_child(state.socket_supervisor, state.wire)

      {:ok,
       %{
         state
         | wire: nil,
           wire_monitor: nil,
           drain_timer: nil,
           finishing?: false,
           finished?: true
       }}
    else
      _ -> :error
    end
  end

  defp complete_input(_state), do: :error

  defp advance(%{finishing?: true, config: %{model: model}} = state, {:usage, model}),
    do: complete_input(state)

  defp advance(state, {:usage, _model}), do: {:ok, state}

  defp advance(state, :ignore), do: {:ok, state}

  defp advance(%{turn: nil} = state, :start) do
    turn = make_ref()
    with :ok <- emit(state, :speech_started, turn_ref: turn), do: {:ok, %{state | turn: turn}}
  end

  defp advance(state, :start), do: {:ok, state}

  defp advance(
         %{turn: nil, audio_since_boundary?: false, manual_final_pending?: false} = state,
         {:final, _}
       ),
       do: {:ok, state}

  defp advance(state, {kind, text}) do
    with {:ok, state} <- advance(state, :start) do
      case kind do
        :partial ->
          with :ok <- emit(state, :transcript, turn_ref: state.turn, text: text),
               do: {:ok, state}

        :final ->
          endpoint =
            if state.config.turn_detection == :manual, do: :local_gap, else: :provider_semantic

          with :ok <-
                 emit(state, :turn_ended, turn_ref: state.turn, text: text, endpointing: endpoint),
               do:
                 {:ok,
                  %{
                    state
                    | turn: nil,
                      audio_since_boundary?: false,
                      manual_final_pending?: false
                  }}
      end
    end
  end

  defp emit(state, kind, fields) do
    case Event.emit(state.channel, kind, fields) do
      :discarded -> :ok
      result -> result
    end
  end

  defp wire_call(state, operation, arguments) do
    apply(state.wire_module, operation, [state.wire | arguments])
  catch
    :exit, _reason -> {:error, :connection_lost}
  end
end
