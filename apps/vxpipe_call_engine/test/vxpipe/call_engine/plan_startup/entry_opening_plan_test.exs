defmodule Vxpipe.CallEngine.PlanStartup.EntryOpeningPlanTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.{
    CallInvocation,
    Error,
    FlowDefinition,
    FlowDefinitionCompiler,
    PlanStartup,
    RoomAuthority,
    TestCallStartup,
    TestTurnCall
  }

  alias Vxpipe.CallEngine.ResolvedCallPlan.OpeningAudio
  alias Vxpipe.CallEngine.Flow.CapabilitySelection
  alias Vxpipe.CallEngine.Speech.ConversationLanguages

  @inherited_path ["defaults", "capabilities", "text_to_speech"]
  @overridden_path ["participants", "__entry__", "capabilities", "text_to_speech"]

  test "text opening resolves Entry's overridden voice and starts it under the Entry run" do
    configure_tts_transport()

    plan =
      compile_entry_opening(%{type: "text", text: "Thanks for calling."},
        entry_capabilities: %{text_to_speech: deepgram_voice("default")}
      )

    entry = Map.fetch!(plan.participants, "__entry__")

    assert entry.opening == %OpeningAudio{type: :text, text: "Thanks for calling.", url: nil}
    assert entry.capabilities.text_to_speech.provider == "deepgram"
    assert entry.opening_voice_path == @overridden_path

    assert {:ok, runtime} = PlanStartup.opening_runtime(plan, tts_options())
    assert runtime.participant_id == entry.participant_id

    assert {:ok, room} = TestCallStartup.start_call(plan)

    [{authority, _}] =
      Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {plan.tenant_id, room.room_id})

    assert {%{kind: :entry}, _, _} = RoomAuthority.active_participant(:sys.get_state(authority))
    assert_receive {:test_tts_transport_started, _transport, _}, 1_000
  end

  test "equal inherited and override voices pin once and failures report recorded paths" do
    opening = %{type: "text", text: "Hello."}

    inherited = compile_entry_opening(opening)

    overridden =
      compile_entry_opening(opening, entry_capabilities: %{text_to_speech: morse_voice()})

    inherited_entry = Map.fetch!(inherited.participants, "__entry__")
    overridden_entry = Map.fetch!(overridden.participants, "__entry__")

    assert inherited_entry.capabilities.text_to_speech ==
             overridden_entry.capabilities.text_to_speech

    assert inherited_entry.opening_voice_path == @inherited_path
    assert overridden_entry.opening_voice_path == @overridden_path

    pinned_inherited = pin_entry(inherited, ["en"])
    pinned_overridden = pin_entry(overridden, ["en"])

    assert pinned_inherited.capabilities.text_to_speech.languages ==
             pinned_overridden.capabilities.text_to_speech.languages

    assert pinned_inherited.opening_voice_path == @inherited_path
    assert pinned_overridden.opening_voice_path == @overridden_path

    for {plan, path} <- [{inherited, @inherited_path}, {overridden, @overridden_path}] do
      assert {:error, %Error{details: %{"path" => ^path}}} =
               PlanStartup.opening_runtime(plan, broken_tts_options())
    end
  end

  test "explicit none on a direct human call plans no Entry voice and starts no Entry run" do
    plan =
      compile_entry_opening(%{type: "none"},
        receiver: :human,
        entry_capabilities: %{text_to_speech: deepgram_voice("unused-entry-voice")}
      )

    entry = Map.fetch!(plan.participants, "__entry__")
    assert entry.opening == nil
    assert entry.capabilities.text_to_speech == nil
    assert entry.opening_voice_path == nil

    assert {:ok, nil} = PlanStartup.opening_runtime(plan, tts_options())
    assert {:ok, room} = TestCallStartup.start_call(plan)

    [{authority, _}] =
      Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {plan.tenant_id, room.room_id})

    assert :sys.get_state(authority).entry_run == nil
    refute_receive {:test_tts_transport_started, _, _}, 200
  end

  test "a malformed decoded Entry selection is rejected at the recorded path" do
    plan = compile_entry_opening(%{type: "text", text: "Hello."})
    entry = Map.fetch!(plan.participants, "__entry__")

    tampered_selection = %CapabilitySelection{
      kind: :speech_to_text,
      provider: "morse",
      model: "morse",
      credential_name: nil,
      options: %{},
      provider_options: %{},
      languages: []
    }

    tampered_entry = %{
      entry
      | capabilities: %{entry.capabilities | text_to_speech: tampered_selection}
    }

    tampered = %{plan | participants: Map.put(plan.participants, "__entry__", tampered_entry)}

    assert {:error, %Error{details: %{"path" => @inherited_path}}} =
             PlanStartup.validate(tampered, [])
  end

  defp compile_entry_opening(opening, options \\ []) do
    entry = %{type: "entry", opening: opening}

    entry =
      case Keyword.get(options, :entry_capabilities) do
        nil -> entry
        capabilities -> Map.put(entry, :capabilities, capabilities)
      end

    source =
      TestTurnCall.flow()
      |> put_in([:participants, "__entry__"], entry)

    source =
      if Keyword.get(options, :receiver) == :human do
        put_in(source, [:participants, "receiver"], %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        })
      else
        source
      end

    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "entry-opening", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: "entry-opening", revision: 1},
                 initial_variables: %{},
                 transport: %{type: "web"}
               },
               tenant_id: "tenant-entry-opening",
               actor_id: "actor-entry-opening",
               call_id: "call-#{System.unique_integer([:positive])}",
               room_id: "room-#{System.unique_integer([:positive])}"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
    plan
  end

  defp pin_entry(plan, preferences) do
    plan
    |> ConversationLanguages.pin(preferences)
    |> Map.fetch!(:participants)
    |> Map.fetch!("__entry__")
  end

  defp morse_voice do
    %{provider: "morse", model: "morse", options: %{sample_rate: 48_000}}
  end

  defp deepgram_voice(credential_name) do
    voice = %{
      provider: "deepgram",
      model: "flux-opening-voice",
      options: %{encoding: "linear16", sample_rate: 48_000}
    }

    if credential_name, do: Map.put(voice, :credential_name, credential_name), else: voice
  end

  defp tts_options do
    tenant = "tenant-entry-opening"

    bindings = %{
      {tenant, "deepgram", "default"} => %{"api_key" => "synthetic-test-credential"}
    }

    [
      credential_source: {Vxpipe.CallEngine.TestTenantCredentialSource, {self(), bindings}},
      text_to_speech: [
        providers: %{
          Vxpipe.Providers.Deepgram.TTSSession => [
            wire_module: Vxpipe.CallEngine.TestTextToSpeechTransport,
            wire_options: [observer: self()],
            maximum_requests: 2
          ]
        }
      ]
    ]
  end

  defp broken_tts_options do
    [
      text_to_speech: [
        providers: %{
          Vxpipe.Providers.MorseCode.TTSSession => [maximum_requests: 0]
        }
      ]
    ]
  end

  defp configure_tts_transport do
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      Keyword.put(original, :text_to_speech, Keyword.fetch!(tts_options(), :text_to_speech))
    )

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)
  end
end
