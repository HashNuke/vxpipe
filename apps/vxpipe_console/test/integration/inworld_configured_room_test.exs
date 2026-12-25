defmodule Vxpipe.Console.Integration.InworldConfiguredRoomTest do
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
  alias Vxpipe.Providers.LiveModels

  setup do
    if Process.whereis(Repo) == nil, do: start_supervised!(Repo)
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: true)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(owner) end)
    {:ok, keyring} = CredentialKeyring.new("test", %{"test" => :crypto.strong_rand_bytes(32)})

    %{
      options: [
        credential_repository: {CredentialStore, Repo},
        provider_credential_repository: {ProviderCredentialStore, [repo: Repo, keyring: keyring]},
        flow_repository: {FlowStore, Repo}
      ]
    }
  end

  @moduletag :live_providers
  @moduletag :live_inworld
  test "selected Inworld service recognizes public audio from the room", context do
    {plan, room} = published_room(context.options, System.fetch_env!("INWORLD_API_KEY"))
    caller = attach(plan, room, plan.entry_caller)
    receiver = attach(plan, room, plan.entry_receiver)
    await_ready(caller, receiver)
    audio = File.read!(LiveFixture.short_pcm_path()) <> :binary.copy(<<0>>, 64_000)
    events = stream(caller, audio, [], 0)
    events = drain(caller, events, byte_size(audio), System.monotonic_time(:millisecond) + 15_000)
    assert Enum.any?(finals(events), &Regex.match?(~r/\byes\b/i, &1.text))
    retire_room(caller, receiver)
  end

  defp published_room(options, key) do
    assert {:ok, tenant, _} =
             Administration.bootstrap_tenant("Configured Inworld", [:admin], options)

    assert {:ok, service} =
             ProviderCredentials.provision(
               :platform,
               "inworld",
               "configured-inworld",
               "api_key",
               %{"api_key" => key},
               options
             )

    assert {:ok, resolved} =
             ProviderCredentialSource.resolve(
               options,
               tenant.key,
               "inworld",
               "configured-inworld"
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
               actor_id: "configured-inworld-test"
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
      name: "Configured Inworld room",
      incoming_call: %{caller: "caller", handled_by: "receiver"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{
            provider: "inworld",
            model: LiveModels.speech("inworld", :stt),
            credential_name: "configured-inworld",
            languages: ["en"]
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
