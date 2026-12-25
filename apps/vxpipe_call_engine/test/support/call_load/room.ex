defmodule Vxpipe.CallEngine.CallLoad.Room do
  @moduledoc false
  alias Vxpipe.CallEngine

  alias Vxpipe.CallEngine.{
    FlowDefinition,
    CallInvocation,
    FlowDefinitionCompiler,
    TestCallStartup,
    TestTransferConnection
  }

  alias Vxpipe.CallEngine.CallLoad.Sink
  alias Vxpipe.CallEngine.Command.AttachConnection
  alias Vxpipe.CallEngine.Media.AudioFrame
  alias Vxpipe.CallEngine.Provider.MorseCode.{Config, Encoder}

  @external_resource Vxpipe.Providers.Deepgram.LiveFixture.short_pcm_path()
  @spoken_answer File.read!(@external_resource)
  @track %{track_id: "load-mic", codec: :linear16, sample_rate: 16_000, channels: 1}

  def plan(mode) do
    speech = %{provider: "morse", model: "morse", options: %{unit_duration_ms: 20}}
    duplex = %{speech | model: "morse-duplex"}

    agent =
      case mode do
        :llm_tts ->
          %{model_inference: %{provider: "fixture", model: "test:load"}, text_to_speech: speech}

        :sts_provider ->
          %{speech_to_speech: speech}

        :sts_duplex ->
          %{speech_to_speech: duplex}
      end

    {model_type, defaults_capabilities} =
      case mode do
        :llm_tts ->
          {"llm",
           %{
             speech_to_text: %{
               provider: "elevenlabs",
               model: "scribe_v2_realtime",
               vad: true
             }
           }}

        :sts_provider ->
          {"speech_to_speech", %{}}

        :sts_duplex ->
          {"speech_to_speech", %{}}
      end

    source = %{
      schema_version: FlowDefinition.schema_version(),
      wait_sounds: %{call_setup: nil},
      incoming_call: %{caller: "caller", handled_by: "agent"},
      defaults: %{model_type: model_type, capabilities: defaults_capabilities},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "agent" => %{
          type: "agent",
          prompt: "Reply in Morse.",
          tools: %{},
          transfers: [],
          first_message: %{mode: "wait_for_input"},
          capabilities: agent
        }
      },
      limits: %{max_duration_ms: 100_000}
    }

    {:ok, spec} = FlowDefinition.new(source, resource_id: "call-load", revision: 1)

    {:ok, invocation} =
      CallInvocation.new(%{flow: %{id: "call-load", revision: 1}, transport: %{type: "web"}},
        tenant_id: "load-tenant",
        actor_id: "load-actor"
      )

    {:ok, plan} = FlowDefinitionCompiler.compile(spec, invocation, %{host_tools: %{}})
    plan
  end

  defp input_pcm(:llm_tts) do
    @spoken_answer <> :binary.copy(<<0>>, 48_000)
  end

  defp input_pcm(_mode) do
    {:ok, config} = Config.new(unit_duration_ms: 20)
    {:ok, pcm} = Encoder.encode(config, "HI")
    pcm
  end

  def start(plan, mode, supervisor) do
    started = now()

    {:ok, room} =
      Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan,
        credential_source: {CallEngine.TestSpeechCredentialSource, :synthetic}
      )

    admitted = now()
    TestCallStartup.await_prepared(plan)
    caller = Map.fetch!(plan.participants, plan.entry_caller)

    {:ok, command} =
      AttachConnection.new(
        tenant_id: plan.tenant_id,
        actor_id: plan.actor_id,
        room_id: plan.room_id,
        incarnation_id: room.incarnation_id,
        participant_id: caller.participant_id,
        connection_id: "load-#{System.unique_integer([:positive])}",
        deadline: DateTime.add(DateTime.utc_now(), 10, :second)
      )

    {:ok, sink} = DynamicSupervisor.start_child(supervisor, {Sink, observer: self()})

    {:ok, connection} =
      DynamicSupervisor.start_child(
        supervisor,
        {TestTransferConnection,
         command: command, output: sink, observer: self(), input_track: @track}
      )

    {:ok, _attachment} = GenServer.call(connection, :attach)
    TestCallStartup.await_ready(plan.room_id)
    attachment = TestTransferConnection.attachment(command)
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})
    {:dictionary, dictionary} = Process.info(authority, :dictionary)
    [root | _] = Keyword.fetch!(dictionary, :"$ancestors")

    %{
      plan: plan,
      mode: mode,
      command: command,
      sink: sink,
      connection: connection,
      attachment: attachment,
      authority: authority,
      root: root,
      pcm: input_pcm(mode),
      admission_ms: admitted - started,
      startup_ms: now() - started
    }
  end

  def feed(context, turn, observer, first_sequence, extra_silence) do
    pcm = context.pcm <> :binary.copy(<<0>>, extra_silence)

    {samples, rejected, sent_bytes} =
      pcm
      |> chunks()
      |> Enum.with_index(first_sequence)
      |> Enum.reduce_while({[], 0, 0}, fn {pcm, sequence}, {samples, rejected, bytes} ->
        if context.mode == :llm_tts and turn == 2 and bytes >= byte_size(@spoken_answer) and
             barge_requested?() do
          {:halt, {samples, rejected, bytes}}
        else
          elapsed_start = now()
          frame = input_frame(context, pcm, sequence)
          barge_packet? = context.mode == :llm_tts and turn == 3 and sequence == first_sequence

          result =
            TestTransferConnection.run(context.command, fn ->
              if barge_packet?, do: send(observer, {:barge_packet, now()})

              if context.mode == :llm_tts,
                do: CallEngine.push_audio(context.attachment, frame),
                else: CallEngine.push_speech_to_speech_audio(context.attachment, frame)
            end)

          elapsed = now() - elapsed_start
          delay = if context.mode == :llm_tts, do: max(0, ceil(10 - elapsed)), else: 10
          Process.sleep(delay)

          {:cont,
           {[elapsed | samples], rejected + if(result == :ok, do: 0, else: 1),
            bytes + byte_size(pcm)}}
        end
      end)

    send(observer, {:input_finished, turn, samples, rejected, byte_size(pcm) - sent_bytes})
  end

  defp input_frame(context, pcm, sequence) do
    struct!(
      AudioFrame,
      Map.merge(
        Map.take(
          context.command,
          [:tenant_id, :room_id, :incarnation_id, :participant_id, :connection_id]
        ),
        Map.merge(@track, %{
          payload: pcm,
          sequence_number: sequence,
          timestamp: sequence * 160,
          received_at: System.monotonic_time(:millisecond)
        })
      )
    )
  end

  defp barge_requested? do
    receive do
      :barge_on_next_packet -> true
    after
      0 -> false
    end
  end

  def members(root) do
    [
      root
      | Enum.flat_map(Supervisor.which_children(root), fn
          {_, pid, :supervisor, _} when is_pid(pid) -> members(pid)
          {_, pid, _, _} when is_pid(pid) -> [pid]
          _ -> []
        end)
    ]
  catch
    :exit, _ -> [root]
  end

  def cleanup(plan) do
    case Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id}) do
      [{authority, _}] ->
        case Process.info(authority, :dictionary) do
          {:dictionary, dictionary} ->
            [root | _] = Keyword.fetch!(dictionary, :"$ancestors")
            stop(root)

          nil ->
            :ok
        end

      [] ->
        :ok
    end
  end

  def stop_helpers(context, supervisor) do
    Enum.each([context.sink, context.connection], fn pid ->
      ref = Process.monitor(pid)
      :ok = DynamicSupervisor.terminate_child(supervisor, pid)

      receive do
        {:DOWN, ^ref, :process, ^pid, _} -> :ok
      after
        2_000 -> raise "helper cleanup timeout"
      end
    end)
  end

  def stop(root) do
    monitors = Enum.map(members(root), &{&1, Process.monitor(&1)})
    result = DynamicSupervisor.terminate_child(CallEngine.RoomSupervisor, root)
    true = result in [:ok, {:error, :not_found}]

    Enum.each(monitors, fn {pid, ref} ->
      receive do
        {:DOWN, ^ref, :process, ^pid, _} -> :ok
      after
        2_000 -> raise "room cleanup timeout"
      end
    end)

    length(monitors)
  end

  defp chunks(<<>>), do: []
  defp chunks(<<chunk::binary-size(320), rest::binary>>), do: [chunk | chunks(rest)]
  defp chunks(rest), do: [rest]
  defp now, do: System.monotonic_time(:microsecond) / 1_000
end
