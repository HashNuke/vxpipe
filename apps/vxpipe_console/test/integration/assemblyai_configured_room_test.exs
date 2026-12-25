defmodule Vxpipe.Console.Integration.AssemblyAIConfiguredRoomTest do
  use ExUnit.Case, async: false
  @moduletag :capture_log
  @moduletag timeout: 90_000

  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.{CallInvocation, FlowDefinition, FlowDefinitionCompiler}
  alias Vxpipe.CallEngine.Command.AttachConnection
  alias Vxpipe.CallEngine.Event.ParticipantTranscription
  alias Vxpipe.CallEngine.Media.AudioFrame
  alias Vxpipe.Calls.{Administration, ProviderCredentials, ProviderCredentialSource}
  alias Vxpipe.Console.Test.SpeechConnection

  alias Vxpipe.Persistence.{
    FlowStore,
    CredentialKeyring,
    CredentialStore,
    ProviderCredentialStore,
    Repo
  }

  alias Vxpipe.Providers.Deepgram.LiveFixture
  alias Vxpipe.Providers.AssemblyAI.STTSession

  setup do
    if Process.whereis(Repo) == nil, do: start_supervised!(Repo)
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: true)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(owner) end)
    {:ok, keyring} = CredentialKeyring.new("test", %{"test" => :crypto.strong_rand_bytes(32)})
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)

    %{
      original: original,
      options: [
        credential_repository: {CredentialStore, Repo},
        provider_credential_repository: {ProviderCredentialStore, [repo: Repo, keyring: keyring]},
        flow_repository: {FlowStore, Repo}
      ]
    }
  end

  test "the configured room admits PCM and publishes revised text at the provider endpoint",
       context do
    server = start_supervised!({Vxpipe.CallEngine.TestSpeechWireServer, owner: self()})

    configure(context.original,
      wire_module: Vxpipe.Console.Test.AssemblyAISocket,
      wire_options: [endpoint: Vxpipe.CallEngine.TestSpeechWireServer.endpoint(server)]
    )

    {plan, room} = published_room(context.options, "fixture-room-key")
    caller = attach(plan, room, plan.entry_caller)
    receiver = attach(plan, room, plan.entry_receiver)
    # Both humans inherit the call STT, so two recognizer sessions connect.
    # Begin both; the transcript simulation below runs on each peer and the
    # assertion filters to the caller participant.
    assert_receive {:speech_wire_connected, peer_a}, 5000
    assert_receive {:speech_wire_connected, peer_b}, 5000

    for peer <- [peer_a, peer_b] do
      send(peer, {:send, [{:text, ~s({"type":"Begin","id":"test-room"})}]})
    end

    await_ready(caller, receiver)
    events = stream(caller, :binary.copy(<<0>>, 3200), [], 0)
    assert_receive {:speech_wire_frame, _peer, :binary, _}, 5000

    for peer <- [peer_a, peer_b] do
      send(
        peer,
        {:send,
         [
           {:text, ~s({"type":"SpeechStarted"})},
           {:text, ~s({"type":"Turn","turn_order":0,"transcript":"No","end_of_turn":false})},
           {:text, ~s({"type":"Turn","turn_order":0,"transcript":"Yes.","end_of_turn":true})}
         ]}
      )
    end

    caller_id = Map.fetch!(plan.participants, plan.entry_caller).participant_id
    events = await_caller_final(events, caller_id, System.monotonic_time(:millisecond) + 5000)
    assert [%{text: "Yes."}] = finals(events) |> Enum.filter(&(&1.participant_id == caller_id))
    retire_room(caller, receiver)
  end

  @tag :live_providers
  @tag :live_assemblyai
  test "a configured room transcribes the short public answer", context do
    configure(context.original, [])

    {plan, room} =
      published_room(
        context.options,
        System.fetch_env!("ASSEMBLYAI_API_KEY")
      )

    caller = attach(plan, room, plan.entry_caller)
    receiver = attach(plan, room, plan.entry_receiver)
    await_ready(caller, receiver)
    pcm = File.read!(LiveFixture.short_pcm_path()) <> :binary.copy(<<0>>, 128_000)
    events = stream(caller, pcm, [], 0)
    events = drain(caller, events, byte_size(pcm), System.monotonic_time(:millisecond) + 15_000)
    assert [ended] = finals(events)
    assert Regex.match?(~r/\byes\b/i, ended.text)
    assert ended.participant_id == Map.fetch!(plan.participants, plan.entry_caller).participant_id
    retire_room(caller, receiver)
  end

  defp configure(original, wire_options) do
    settings =
      [
        enabled: true,
        media_ingress: [
          maximum_frames: 50,
          maximum_bytes: 262_144,
          maximum_age_ms: 2_000,
          maximum_consecutive_overflows: 5
        ]
      ] ++ wire_options

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      Keyword.put(original, :speech_to_text, providers: %{STTSession => settings})
    )
  end

  defp published_room(options, key) do
    assert {:ok, tenant, _} =
             Administration.bootstrap_tenant("Configured AssemblyAI", [:admin], options)

    assert {:ok, service} =
             ProviderCredentials.provision(
               :platform,
               "assemblyai",
               "configured-assemblyai",
               "api_key",
               %{"api_key" => key},
               options
             )

    assert {:ok, resolved} =
             ProviderCredentialSource.resolve(
               options,
               tenant.key,
               "assemblyai",
               "configured-assemblyai"
             )

    assert resolved.owner == :platform and resolved.id == service.id and
             resolved.version == service.version

    assert {:ok, draft} = Vxpipe.Calls.save_flow(tenant.key, source(), options)
    assert draft.validation_errors == []

    assert {:ok, publication} =
             Vxpipe.Calls.publish_flow(
               tenant.key,
               draft.flow_id,
               draft.revision,
               options
             )

    publication_private? = not String.contains?(:erlang.term_to_binary(publication), key)
    assert publication_private?, "publication exposed a credential"

    assert {:ok, spec} =
             FlowDefinition.new(publication.flow_definition,
               resource_id: publication.flow_id,
               revision: publication.revision
             )

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: publication.flow_id, revision: publication.revision},
                 transport: %{type: "web"}
               },
               tenant_id: tenant.key,
               actor_id: "configured-assemblyai-test"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(spec, invocation, %{host_tools: %{}})

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan,
               credential_source: {ProviderCredentialSource, options}
             )

    {plan, room}
  end

  defp source do
    human = %{
      type: "human",
      connection: %{service: "web", mode: "receive", admission: "start_call"}
    }

    %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      name: "Configured AssemblyAI room",
      incoming_call: %{caller: "caller", handled_by: "receiver"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{
            provider: "assemblyai",
            model: "assemblyai-stt-3-7-realtime-agent",
            credential_name: "configured-assemblyai"
          }
        }
      },
      wait_sounds: nil,
      media_policy: %{save_transcripts: true},
      call_variables: %{sections: %{}},
      participants: %{"caller" => human, "receiver" => human},
      limits: %{max_duration_ms: 60_000}
    }
  end

  defp attach(plan, room, participant_id) do
    participant = Map.fetch!(plan.participants, participant_id)

    assert {:ok, command} =
             AttachConnection.new(
               tenant_id: plan.tenant_id,
               actor_id: plan.actor_id,
               room_id: plan.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: participant.participant_id,
               connection_id: "configured-#{participant_id}",
               deadline: DateTime.add(DateTime.utc_now(), 20, :second)
             )

    connection =
      start_supervised!({SpeechConnection, command: command, observer: self()},
        id: participant_id
      )

    assert {:ok, attachment} = SpeechConnection.attach(connection)

    on_exit(fn ->
      stop_room(attachment.room_authority)
    end)

    %{
      command: command,
      connection: connection,
      attachment: attachment,
      supervisor_id: participant_id
    }
  end

  defp await_ready(caller, receiver) do
    for connection <- [caller.connection, receiver.connection] do
      assert_receive {:configured_speech_ready, ^connection}, 20_000
    end
  end

  defp stream(_caller, "", events, _position), do: events

  defp stream(caller, audio, events, position) do
    size = min(byte_size(audio), 640)
    <<chunk::binary-size(^size), rest::binary>> = audio
    attachment = SpeechConnection.attachment(caller.connection)
    identity = caller.command

    assert :ok =
             CallEngine.push_audio(attachment, %AudioFrame{
               tenant_id: identity.tenant_id,
               room_id: identity.room_id,
               incarnation_id: identity.incarnation_id,
               participant_id: identity.participant_id,
               connection_id: identity.connection_id,
               track_id: "configured-speech",
               codec: :linear16,
               sample_rate: 16_000,
               channels: 1,
               sequence_number: div(position, 640),
               timestamp: div(position, 2),
               payload: chunk,
               received_at: System.monotonic_time(:millisecond)
             })

    ref = make_ref()
    Process.send_after(self(), {:configured_pcm_pace, ref}, div(size, 32))
    events = collect(events, {:pace, ref}, System.monotonic_time(:millisecond) + 2_000)
    stream(caller, rest, events, position + size)
  end

  defp drain(caller, events, position, deadline) do
    if finals(events) == [] do
      assert System.monotonic_time(:millisecond) < deadline,
             "continuous recognition did not settle"

      events = stream(caller, :binary.copy(<<0>>, 640), events, position)
      drain(caller, events, position + 640, deadline)
    else
      events
    end
  end

  defp collect(events, target, deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)
    assert remaining > 0, "configured room observation exceeded its deadline"

    receive do
      {:configured_pcm_pace, ref} when target == {:pace, ref} ->
        events

      {:vxpipe_event, %ParticipantTranscription{} = event} ->
        events = Enum.uniq_by(events ++ [event], & &1.id)
        if target == :final and event.final, do: events, else: collect(events, target, deadline)

      {:configured_speech_closed, _connection} ->
        flunk("configured room closed before acceptance")
    after
      remaining -> flunk("configured room acknowledgement missing")
    end
  end

  defp finals(events), do: Enum.filter(events, & &1.final)

  # Both humans inherit the call STT, so the Turn simulation completes on
  # each session. Keep collecting until the caller session settles.
  defp await_caller_final(events, caller_id, deadline) do
    if Enum.any?(finals(events), &(&1.participant_id == caller_id)) do
      events
    else
      assert System.monotonic_time(:millisecond) < deadline,
             "caller recognition did not settle"

      await_caller_final(collect(events, :final, deadline), caller_id, deadline)
    end
  end

  defp retire_room(caller, receiver) do
    assert {:ok, monitor} =
             CallEngine.monitor_room(
               caller.command.tenant_id,
               caller.command.room_id,
               caller.command.incarnation_id
             )

    stop_supervised!(receiver.supervisor_id)
    stop_supervised!(caller.supervisor_id)
    stop_room(caller.attachment.room_authority)
    assert_receive {:DOWN, ^monitor, :process, _room, _reason}, 5_000
  end

  defp stop_room(authority) do
    GenServer.stop(authority, :shutdown)
  catch
    :exit, {:noproc, _call} -> :ok
  end
end
