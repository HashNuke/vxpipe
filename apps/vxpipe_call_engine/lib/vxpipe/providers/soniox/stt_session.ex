defmodule Vxpipe.Providers.Soniox.STTSession do
  @moduledoc false
  use GenServer
  @behaviour Vxpipe.CallEngine.Speech.STTProvider
  alias Vxpipe.CallEngine.Speech.{Channel, Descriptor, Event, SessionTree, STTProvider}
  alias Vxpipe.Providers.Soniox.{STT, STTSocket, STTTurns}
  @setup_timeout 15_000

  @derive {Inspect, only: [:ready?]}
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
    finished?: false,
    turns: nil,
    ready?: false
  ]

  @impl true
  defdelegate models(), to: Vxpipe.Providers.Soniox.STT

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
        usage_identity: %{provider: :soniox, model: public.model, provenance: :locally_measured},
        readiness: :initialized,
        endpointing: :provider_semantic,
        finite_input?: true,
        speech_start?: true,
        speech_start_evidence: :transcript
      )
    end
  end

  @impl true
  def start_link(options), do: STTProvider.start_link(__MODULE__, options)
  @impl true
  def push_audio(pid, audio), do: GenServer.call(pid, {:push_audio, audio}, 5_000)
  @impl true
  def finish_input(pid), do: GenServer.call(pid, :finish_input, 5000)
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
         socket_supervisor: SessionTree.providers(allocation),
         turns: STTTurns.new()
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
        %{ready?: true, finished?: false, drain_timer: nil} = state
      ) do
    with :ok <- STT.validate_audio(audio),
         :ok <- wire_call(state, :send_audio, [audio]) do
      {:reply, :ok, state}
    else
      _failure -> {:stop, {:shutdown, :session_failed}, {:error, :session_failed}, state}
    end
  end

  def handle_call({:push_audio, _audio}, _from, state),
    do: {:reply, {:error, :session_failed}, state}

  def handle_call(:finish_input, _from, %{finished?: true} = state), do: {:reply, :ok, state}

  def handle_call(:finish_input, _from, %{drain_timer: timer} = state) when is_reference(timer),
    do: {:reply, :ok, state}

  def handle_call(:finish_input, _from, %{ready?: true} = state) do
    case wire_call(state, :finish_input, []) do
      :ok ->
        {:reply, :ok, %{state | drain_timer: Process.send_after(self(), :drain_timeout, 15_000)}}

      _ ->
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
    with :ok <- wire_call(state, :configure, [STT.start_payload(state.config)]),
         :ok <- Event.emit(state.channel, :ready, readiness: :initialized) do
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
    with true <- byte_size(payload) <= 262_144,
         {:ok, msg} when is_map(msg) <- JSON.decode(payload),
         false <- Map.has_key?(msg, "error_code"),
         tokens when is_list(tokens) <-
           Map.get(msg, "tokens", if(msg["finished"] == true, do: [])),
         {:ok, turns, events} <- STTTurns.advance(state.turns, tokens),
         true <-
           Enum.all?(events, fn {kind, fields} ->
             Event.emit(state.channel, kind, fields) in [:ok, :discarded]
           end) do
      finish_response(%{state | turns: turns}, Map.get(msg, "finished", false))
    else
      _ -> {:stop, {:shutdown, :session_failed}, state}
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

  def handle_info(:drain_timeout, %{drain_timer: timer} = state) when is_reference(timer),
    do: {:stop, {:shutdown, :session_failed}, state}

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def format_status(status) do
    status
    |> Map.put(:state, :soniox_stt)
    |> Map.put(:message, :redacted)
    |> Map.put(:reason, :redacted)
    |> Map.put(:log, [])
  end

  defp finish_response(state, false), do: {:noreply, state}

  defp finish_response(%{drain_timer: timer, turns: %{turn: nil}} = state, true)
       when is_reference(timer) do
    case Event.emit(state.channel, :input_finished) do
      :ok ->
        Process.cancel_timer(timer)
        Process.demonitor(state.wire_monitor, [:flush])
        DynamicSupervisor.terminate_child(state.socket_supervisor, state.wire)
        {:noreply, %{state | wire: nil, wire_monitor: nil, drain_timer: nil, finished?: true}}

      _ ->
        {:stop, {:shutdown, :session_failed}, state}
    end
  end

  defp finish_response(state, _), do: {:stop, {:shutdown, :session_failed}, state}

  defp wire_call(state, operation, arguments) do
    apply(state.wire_module, operation, [state.wire | arguments])
  catch
    :exit, _reason -> {:error, :connection_lost}
  end
end
