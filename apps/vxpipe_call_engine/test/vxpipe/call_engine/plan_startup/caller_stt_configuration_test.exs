defmodule Vxpipe.CallEngine.PlanStartup.CallerSTTConfigurationTest do
  use ExUnit.Case, async: false
  @moduletag :capture_log

  alias Vxpipe.CallEngine.{
    CallInvocation,
    FlowDefinition,
    FlowDefinitionCompiler,
    PlanStartup
  }

  alias Vxpipe.CallEngine.TestTenantCredentialSource
  alias Vxpipe.Providers.Google.{STT, STTSession}
  alias Vxpipe.Providers.MorseCode.STSSession

  test "ordinary human Google STT retains private configuration and actual fake-wire startup" do
    alias Vxpipe.CallEngine.Speech.{CapabilityTree, Event, Session}

    assert {:ok, startup} =
             PlanStartup.new(plan(), options())

    runtime =
      startup.speech_to_text_runtimes[startup.caller.participant_id]
      |> Vxpipe.CallEngine.SpeechRecognizerTestConfig.native()

    assert {STTSession, public} = runtime.provider
    tree = start_supervised!({CapabilityTree, owner: self()})

    assert {:ok, session, :starting} =
             Session.start(CapabilityTree.scope(tree),
               provider: STTSession,
               options: public,
               private: runtime.provider_private,
               owner: self()
             )

    assert_receive {:test_google_stt_started, wire, connection}, 1_000
    assert connection.headers == [{"x-goog-api-key", "synthetic-output-stt-private"}]
    assert_receive {:test_google_stt_control, ^wire, payload}, 1_000
    assert JSON.decode!(payload)["setup"]["model"] == "models/gemini-3.5-transcribe-live"
    refute payload =~ "synthetic-output-stt-private"
    assert_receive {:vxpipe_speech, %Event{session: ^session, kind: :ready} = ready}
    assert :ok = Session.ack(session, ready)
    recognizer = Session.provider(session)
    assert :sys.get_state(recognizer).config.api_key == "synthetic-output-stt-private"

    refute inspect(:sys.get_status(recognizer)) =~ "synthetic-output-stt-private"
    refute inspect(startup) =~ "synthetic-output-stt-private"
    refute inspect(runtime) =~ "synthetic-output-stt-private"

    refute_received {:test_google_stt_audio, _, _}
    monitor = Process.monitor(recognizer)
    assert :ok = Session.close(session)
    assert_receive {:DOWN, ^monitor, :process, ^recognizer, _}, 1_000
  end

  test "startup keeps human credentials independent of the native agent" do
    plan = plan()
    assert {:ok, startup} = PlanStartup.new(plan, options())
    runtime = startup.speech_to_speech

    human =
      startup.speech_to_text_runtimes[startup.caller.participant_id]
      |> Vxpipe.CallEngine.SpeechRecognizerTestConfig.native()

    assert {STTSession, public} = human.provider
    private = human.provider_private
    assert %STT{api_key: "synthetic-output-stt-private", sample_rate: 16_000} = private[:config]
    assert private[:wire_module] == Vxpipe.CallEngine.TestGoogleSTTTransport
    assert private[:wire_options] == [observer: self(), ready_on_start: true]
    assert public[:model] == "gemini-3.5-transcribe-live"
    refute Keyword.has_key?(public, :api_key)

    assert {:ok, shared} = Vxpipe.AgentRuntime.Prompt.load(:shared)

    assert Keyword.fetch!(runtime.provider_private, :activation).system_prompt ==
             shared.text <> "\n\nReply privately."

    refute inspect(startup) =~ "synthetic-output-stt-private"
    refute inspect(runtime) =~ "synthetic-output-stt-private"
    assert_received {:tenant_credential_resolved, "tenant-output-config", "google", "recognizer"}
  end

  test "human Google recognition requires matching credentials without host enablement" do
    plan = plan()

    for registry <- [%{}, %{STTSession => [enabled: false]}] do
      settings = Keyword.put(options(), :speech_to_text, providers: registry)
      assert :ok = PlanStartup.validate(plan, settings)
      assert {:ok, _startup} = PlanStartup.new(plan, settings)
    end

    for credentials <- [
          %{},
          %{{"other-tenant", "google", "recognizer"} => %{"api_key" => "wrong-tenant"}}
        ] do
      settings =
        Keyword.put(
          options(),
          :credential_source,
          {TestTenantCredentialSource, {self(), credentials}}
        )

      assert {:error, _error} = PlanStartup.new(plan, settings)
      refute_received {:test_google_stt_started, _, _}
    end
  end

  defp google do
    %{
      provider: "google",
      model: "gemini-3.5-transcribe-live",
      credential_name: "recognizer",
      options: %{sample_rate: 16_000}
    }
  end

  defp plan do
    source = %{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      wait_sounds: %{call_setup: nil},
      defaults: %{model_type: "llm", capabilities: %{speech_to_text: google()}},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "assistant" => %{
          type: "agent",
          prompt: "Reply privately.",
          tools: %{},
          transfers: [],
          first_message: %{mode: "wait_for_input"},
          model_type: "speech_to_speech",
          capabilities: %{
            speech_to_speech: %{
              provider: "morse",
              model: "morse",
              options: %{sample_rate: 16_000}
            }
          }
        }
      }
    }

    assert {:ok, spec} = FlowDefinition.new(source, resource_id: "output-config", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(
               %{flow: %{id: "output-config", revision: 1}, transport: %{type: "web"}},
               tenant_id: "tenant-output-config",
               actor_id: "actor-output-config"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(spec, invocation, %{host_tools: %{}})
    plan
  end

  defp options do
    [
      credential_source:
        {TestTenantCredentialSource,
         {self(),
          %{
            {"tenant-output-config", "google", "recognizer"} => %{
              "api_key" => "synthetic-output-stt-private"
            }
          }}},
      speech_to_speech: [providers: %{STSSession => [enabled: true]}],
      text_to_speech: [providers: %{}],
      speech_to_text: [
        providers: %{
          STTSession => [
            enabled: true,
            media_ingress: [],
            wire_module: Vxpipe.CallEngine.TestGoogleSTTTransport,
            wire_options: [observer: self(), ready_on_start: true]
          ]
        }
      ]
    ]
  end
end
