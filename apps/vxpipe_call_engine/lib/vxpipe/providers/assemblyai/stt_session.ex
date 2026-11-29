defmodule Vxpipe.Providers.AssemblyAI.STTSession do
  @moduledoc false
  use GenServer
  @behaviour Vxpipe.CallEngine.Speech.STTProvider
  alias Vxpipe.CallEngine.Speech.{Channel, Descriptor, Event, SessionTree, STTProvider}
  alias Vxpipe.Providers.AssemblyAI.{STT, STTSocket, STTTurns}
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
    turns: nil,
    pending_audio: <<>>,
    ready?: false,
    finishing?: false,
    finished?: false
  ]

  @impl true
  defdelegate models(), to: Vxpipe.Providers.AssemblyAI.STT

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
        usage_identity: %{
          provider: :assemblyai,
          model: public.model,
          provenance: :locally_measured
        },
        readiness: :provider_acknowledged,
        endpointing: :provider_semantic,
        speech_start?: true,
        turn_finalize?: public.mode == :manual,
        finite_input?: true
      )
    end
  end

  @impl true
  def start_link(options), do: STTProvider.start_link(__MODULE__, options)
  @impl true
  def push_audio(pid, audio), do: GenServer.call(pid, {:push_audio, audio}, 5_000)
  @impl true
  def input_activity(pid, :ended), do: GenServer.call(pid, :force_endpoint, 5_000)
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
           shutdown: 1500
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
  def handle_call({:push_audio, audio}, _from, %{finishing?: false, finished?: false} = state)
      when is_binary(audio) and byte_size(audio) in 1..32_000 and rem(byte_size(audio), 2) == 0 do
    if byte_size(state.pending_audio) + byte_size(audio) > 64_000 do
      {:reply, {:error, :busy}, state}
    else
      state = %{state | pending_audio: state.pending_audio <> audio}

      case send_frames(state) do
        {:ok, state} -> {:reply, :ok, state}
        _ -> {:stop, {:shutdown, :session_failed}, {:error, :session_failed}, state}
      end
    end
  end

  def handle_call(
        :force_endpoint,
        _from,
        %{ready?: true, finishing?: false, finished?: false, config: %{mode: :manual}} = state
      ) do
    with :ok <- send_remainder(state),
         :ok <- wire_call(state, :force_endpoint, []) do
      {:reply, :ok, %{state | pending_audio: <<>>}}
    else
      _ -> {:stop, {:shutdown, :session_failed}, {:error, :session_failed}, state}
    end
  end

  def handle_call(:force_endpoint, _from, state), do: {:reply, {:error, :session_failed}, state}

  def handle_call({:push_audio, _audio}, _from, state),
    do: {:reply, {:error, :session_failed}, state}

  def handle_call(:finish_input, _from, %{finishing?: true} = state), do: {:reply, :ok, state}
  def handle_call(:finish_input, _from, %{finished?: true} = state), do: {:reply, :ok, state}

  def handle_call(:finish_input, _from, %{ready?: true} = state) do
    with :ok <- send_remainder(state), :ok <- wire_call(state, :finish_input, []) do
      {:reply, :ok,
       %{
         state
         | finishing?: true,
           pending_audio: <<>>,
           drain_timer: Process.send_after(self(), :drain_timeout, @drain_timeout)
       }}
    else
      _failure ->
        {:stop, {:shutdown, :session_failed}, {:error, :session_failed}, state}
    end
  end

  def handle_call(:finish_input, _from, state), do: {:reply, {:error, :session_failed}, state}

  def handle_call(:close, _from, state) do
    if state.ready? and not state.finishing? and not state.finished?,
      do: wire_call(state, :finish_input, [])

    {:stop, :normal, :ok, state}
  end

  @impl true
  def handle_info({:vxpipe_stt_transport, wire, {:message, payload}}, %{wire: wire} = state) do
    case STTTurns.decode(state.turns, payload) do
      {:ok, turns, :ignore} ->
        {:noreply, %{state | turns: turns}}

      {:ok, _turns, :terminated} ->
        finish(state)

      {:ok, turns, {kind, fields}} ->
        with result when result in [:ok, :discarded] <- Event.emit(state.channel, kind, fields),
             {:ok, state} <- after_event(%{state | turns: turns}, kind) do
          {:noreply, state}
        else
          _ -> {:stop, {:shutdown, :session_failed}, state}
        end

      _ ->
        {:stop, {:shutdown, :session_failed}, state}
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
    |> Map.put(:state, :assemblyai_stt)
    |> Map.put(:message, :redacted)
    |> Map.put(:reason, :redacted)
    |> Map.put(:log, [])
  end

  defp finish(%{finishing?: true} = state) do
    with true <- STTTurns.finished?(state.turns),
         :ok <- Event.emit(state.channel, :input_finished) do
      Process.cancel_timer(state.drain_timer)
      Process.demonitor(state.wire_monitor, [:flush])

      {:noreply,
       %{
         state
         | wire: nil,
           wire_monitor: nil,
           drain_timer: nil,
           finishing?: false,
           finished?: true
       }}
    else
      _ -> {:stop, {:shutdown, :session_failed}, state}
    end
  end

  defp finish(state), do: {:stop, {:shutdown, :session_failed}, state}

  defp after_event(state, :ready) do
    Process.cancel_timer(state.setup_timer)
    send_frames(%{state | ready?: true, setup_timer: nil})
  end

  defp after_event(state, _), do: {:ok, state}

  defp send_frames(
         %{ready?: true, pending_audio: <<frame::binary-size(1600), rest::binary>>} = state
       ) do
    with :ok <- wire_call(state, :send_audio, [frame]),
         do: send_frames(%{state | pending_audio: rest})
  end

  defp send_frames(state), do: {:ok, state}

  defp send_remainder(%{pending_audio: <<>>}), do: :ok

  defp send_remainder(%{pending_audio: data} = state) do
    padding = max(640 - byte_size(data), 0)
    wire_call(state, :send_audio, [data <> :binary.copy(<<0>>, padding)])
  end

  defp wire_call(state, operation, arguments) do
    apply(state.wire_module, operation, [state.wire | arguments])
  catch
    :exit, _reason -> {:error, :connection_lost}
  end
end
