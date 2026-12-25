defmodule Vxpipe.Console.RecordingAdmissionTest do
  use ExUnit.Case, async: false

  alias Vxpipe.Artifacts.TestObjectStore

  alias Vxpipe.CallEngine.{
    CallInvocation,
    Flow,
    FlowCompiler,
    RoomRecording,
    TestCallStartup
  }

  alias Vxpipe.Console.RecordingConfiguration
  alias Vxpipe.Gateway.CallAdmission
  alias Vxpipe.Gateway.Telephony.CallIngress
  alias Vxpipe.Gateway.Telephony.SIP.Asterisk.Directory
  alias Vxpipe.Gateway.Telephony.SIP.Trunk

  @pbx %{
    "server" => "pbx.example.test",
    "port" => 5061,
    "ip" => "172.20.0.2",
    "bind" => "172.20.0.1",
    "ca_file" => "/example/ca.crt",
    "media_ports" => [28000, 28019],
    "remote_media_ports" => [18000, 18100]
  }
  @trunk %{
    "tenant" => "tenantkey1234567",
    "service" => "local",
    "trunk" => "local",
    "domain" => "127.0.0.1",
    "bind" => ["127.0.0.1", 25060],
    "peers" => [["127.0.0.1", 5060]],
    "numbers" => ["+15550001000"],
    "media_ip" => "127.0.0.1",
    "media_ports" => [28000, 28019],
    "remote_media_ips" => ["127.0.0.1"],
    "remote_media_ports" => [1024, 65535]
  }

  test "Asterisk and SIP listeners inherit the production writer before Console mounts HTTP" do
    config = production_config()
    settings = get_in(config, [:vxpipe_console, :recording])
    assert {:ok, recording} = RecordingConfiguration.build(settings)
    assert Keyword.fetch!(recording, :enabled)
    assert Keyword.fetch!(recording, :targets) == [:room_track, :individual_tracks]

    for ingress <- sip_listeners(config) do
      assert get_in(ingress, [:archive, :enabled])
      assert Keyword.fetch!(ingress, :recording) == recording
    end
  end

  test "an explicit telephony denial wins over the installation recording writer" do
    override = {CallIngress, backend: {CallAdmission, recording: [enabled: false]}}

    config =
      put_in(
        production_config(),
        [:vxpipe_gateway, Vxpipe.Gateway.Application, :http, :telephony, :handler],
        override
      )

    assert_archive_without_recording(config)
  end

  test "without storage both listeners still archive calls without configuring a recorder" do
    assert_archive_without_recording(production_config(""))
  end

  test "production storage starts real writers only for calls whose admitted revision opts in" do
    [asterisk, _trunk] = sip_listeners(production_config())
    settings = Keyword.fetch!(asterisk, :recording)
    assert Keyword.fetch!(settings, :enabled)

    recording =
      Keyword.update!(settings, :writer, fn {module, options} ->
        {module,
         options
         |> Keyword.delete(:metadata)
         |> Keyword.merge(
           object_store: TestObjectStore,
           object_store_options: [observer: self()]
         )}
      end)

    for {policy, enabled?} <- [
          {%{}, false},
          {%{media_policy: %{record_audio: false}}, false},
          {%{media_policy: %{record_audio: true}}, true}
        ] do
      plan = plan(policy)
      assert {:ok, room} = TestCallStartup.start_call(plan, recording: recording)
      assert room.recording_configured
      assert room.record_audio_requested == enabled?
      recorder = GenServer.whereis(RoomRecording.ref(room.incarnation_id))

      if enabled? do
        assert is_pid(recorder)
        assert_receive {:test_object_store_opened, _, %{kind: :room_track} = spec}, 2_000
        assert spec.tenant_id == plan.tenant_id
        assert spec.call_id == plan.call_id
        assert spec.room_id == room.room_id
        assert spec.incarnation_id == room.incarnation_id
      else
        assert recorder == nil
        refute_received {:test_object_store_opened, _, _}
      end
    end
  end

  defp assert_archive_without_recording(config) do
    for ingress <- sip_listeners(config) do
      assert get_in(ingress, [:archive, :enabled])
      assert [enabled: false] = recording = Keyword.fetch!(ingress, :recording)
      plan = plan(%{media_policy: %{record_audio: true}})
      assert {:ok, room} = TestCallStartup.start_call(plan, recording: recording)
      assert room.record_audio_requested
      refute room.recording_configured
      refute GenServer.whereis(RoomRecording.ref(room.incarnation_id))
    end
  end

  defp sip_listeners(config) do
    children =
      config
      |> Keyword.fetch!(:vxpipe_gateway)
      |> Keyword.fetch!(Vxpipe.Gateway.Application)
      |> Keyword.update!(:http, &Keyword.put_new(&1, :enabled, false))
      |> Vxpipe.Gateway.Application.child_specs()

    {Directory, {_servers, asterisk}} = List.keyfind(children, Directory, 0)

    %{start: {Trunk, :start_link, [{_config, trunk}]}} =
      Enum.find(children, &match?(%{id: {Trunk, _, _}}, &1))

    for listener <- [asterisk, trunk] do
      {CallIngress, options} = listener.handler
      {CallAdmission, backend} = Keyword.fetch!(options, :backend)
      CallAdmission.CallEngineOptions.build(backend)
    end
  end

  defp production_config(bucket \\ "call-recordings") do
    variables = %{
      "STORAGE_BUCKET" => bucket,
      "VXPIPE_ASTERISK_SERVERS" => JSON.encode!([@pbx]),
      "VXPIPE_SIP_TRUNKS" => JSON.encode!([@trunk]),
      "VXPIPE_DB_URL" => "postgres://localhost/recording_admission",
      "SECRET_KEY_BASE" => String.duplicate("recording-admission-test-", 4),
      "APP_HOST" => "console.example.test"
    }

    unset =
      ~w(VXPIPE_CREDENTIAL_KEY_ID VXPIPE_CREDENTIAL_KEYS VXPIPE_ENCRYPTION_KEY VXPIPE_SETUP_TOKEN)

    previous = Map.new(Map.keys(variables) ++ unset, &{&1, System.get_env(&1)})
    Enum.each(unset, &System.delete_env/1)
    System.put_env(variables)

    on_exit(fn ->
      Enum.each(previous, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)
    end)

    Path.expand("../../../../../config/runtime.exs", __DIR__)
    |> Config.Reader.read!(env: :prod)
  end

  defp plan(policy) do
    account = "ba8bf3c6-824b-42ca-86c7-b89d6be83624"

    caller = %{
      type: "human",
      connection: %{
        service: "asterisk_" <> account,
        connection_type: "sip",
        sip_credential_id: account,
        mode: "receive",
        admission: "start_call"
      }
    }

    receiver = %{
      type: "human",
      connection: %{service: "web", mode: "receive", admission: "start_call"}
    }

    input =
      Map.merge(
        %{
          schema_version: Vxpipe.CallEngine.Flow.schema_version(),
          incoming_call: %{caller: "caller", handled_by: "receiver"},
          wait_sounds: nil,
          defaults: %{model_type: "llm", capabilities: %{}},
          participants: %{"caller" => caller, "receiver" => receiver}
        },
        policy
      )

    assert {:ok, spec} = Flow.new(input, resource_id: "support", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(
               %{flow: %{id: "support", revision: 1}, transport: %{type: "telephony"}},
               tenant_id: "tenant",
               actor_id: "actor"
             )

    assert {:ok, plan} = FlowCompiler.compile(spec, invocation, %{host_tools: %{}})
    plan
  end
end
