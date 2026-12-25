defmodule Vxpipe.Persistence.EntryOpeningCodecTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.{
    CallInvocation,
    Error,
    FlowDefinition,
    FlowDefinitionCompiler,
    PlanStartup,
    TestCallStartup
  }

  alias Vxpipe.CallEngine.Flow.CapabilitySelection
  alias Vxpipe.CallEngine.Flow.CapabilityRequirements
  alias Vxpipe.CallEngine.ResolvedCallPlan.OpeningAudio
  alias Vxpipe.CallEngine.Speech.ConversationLanguages
  alias Vxpipe.Persistence.ResolvedPlanCodec

  @inherited_path ["defaults", "capabilities", "text_to_speech"]
  @overridden_path ["participants", "__entry__", "capabilities", "text_to_speech"]

  test "entry text opening, voice and recorded path round-trip and start" do
    {_flow, plan} = compile_entry_flow(%{type: "text", text: "Thanks for calling."})
    entry = Map.fetch!(plan.participants, "__entry__")

    assert entry.opening == %OpeningAudio{type: :text, text: "Thanks for calling.", url: nil}
    assert entry.capabilities.text_to_speech.provider == "morse"
    assert entry.opening_voice_path == @inherited_path

    assert {:ok, decoded} = plan |> ResolvedPlanCodec.encode() |> ResolvedPlanCodec.decode()
    decoded_entry = Map.fetch!(decoded.participants, "__entry__")

    assert decoded_entry.opening == entry.opening
    assert decoded_entry.capabilities.text_to_speech == entry.capabilities.text_to_speech
    assert decoded_entry.opening_voice_path == @inherited_path

    assert {:ok, runtime} = PlanStartup.opening_runtime(decoded, [])
    assert runtime.participant_id == decoded_entry.participant_id
    assert_started(decoded)
  end

  test "a stored staff handler survives strict decoding" do
    {_, plan} = compile_entry_flow(%{type: "none"})
    handler = %Vxpipe.CallEngine.Flow.PhoneHandler{fallback: "desk"}
    caller = plan.participants["caller"]

    staff = %{
      caller
      | connection: %{
          caller.connection
          | mode: :dial,
            admission: :transfer,
            ring_timeout_ms: 5000
        }
    }

    plan = %{
      plan
      | phone_handler: handler,
        participants: Map.put(plan.participants, "desk", staff)
    }

    for invalid <- [Map.delete(handler, :fallback), Map.put(handler, :extra, true)] do
      assert {:error, :invalid_stored_call_plan} =
               %{plan | phone_handler: invalid}
               |> ResolvedPlanCodec.encode()
               |> ResolvedPlanCodec.decode()
    end

    assert {:ok, ^plan} = plan |> ResolvedPlanCodec.encode() |> ResolvedPlanCodec.decode()
  end

  test "legacy plan bytes and digests survive the staff timer upgrade" do
    {_, plan} = compile_entry_flow(%{type: "none"})

    legacy =
      plan
      |> Map.drop([:phone_handler, :diagnostic, :data_requests])
      |> update_in(
        [Access.key(:participants), "caller", Access.key(:connection)],
        &Map.drop(&1, [:ring_timeout_ms, :connection_type, :sip_credential_id])
      )
      |> :erlang.term_to_binary([:deterministic])

    assert {:ok, ^plan} = ResolvedPlanCodec.decode(legacy)
    assert legacy == ResolvedPlanCodec.encode(plan)
  end

  test "stored plans must match the current schema at the root and on participants" do
    {_flow, plan} = compile_entry_flow(%{type: "none"})
    caller = plan.participants["caller"]

    for obsolete <- [
          Map.put(plan, :opening_audio, nil),
          %{plan | schema_version: "20260915.01"},
          put_in(
            plan.participants["caller"].capabilities,
            Map.put(caller.capabilities, :output_speech_to_text, nil)
          ),
          put_in(plan.participants["caller"], Map.delete(caller, :opening_voice_path)),
          put_in(
            plan.participants["caller"].connection,
            Map.delete(caller.connection, :caller_id)
          )
        ] do
      assert {:error, :invalid_stored_call_plan} =
               obsolete |> :erlang.term_to_binary() |> ResolvedPlanCodec.decode()
    end
  end

  test "current plans round-trip pinned direction, caller ID, instructions and policy" do
    {_flow, plan} = compile_entry_flow(%{type: "none"})
    caller = plan.participants["caller"]
    {:ok, protocol} = Vxpipe.CallEngine.AgentProtocol.capture()

    bound = %{
      caller
      | outbound_from: "+15550001201",
        connection: %{caller.connection | mode: :dial, caller_id: %{type: :incoming_number}}
    }

    plan = %{
      plan
      | direction: :outgoing,
        ring_timeout_ms: 5_000,
        agent_protocol: protocol,
        tenant_timezone: "America/Argentina/Buenos_Aires",
        transfer_policy: %{plan.transfer_policy | recovery_destination: "staff"},
        participants: Map.put(plan.participants, "caller", bound)
    }

    assert {:ok, ^plan} = plan |> ResolvedPlanCodec.encode() |> ResolvedPlanCodec.decode()
  end

  test "equal inherited and override voices keep distinct paths through pin and codec" do
    opening = %{type: "text", text: "Hello."}
    voice = %{provider: "morse", model: "morse", options: %{sample_rate: 48_000}}

    {_flow, inherited} = compile_entry_flow(opening)

    {_flow, overridden} =
      compile_entry_flow(opening, entry_capabilities: %{text_to_speech: voice})

    inherited_entry = Map.fetch!(inherited.participants, "__entry__")
    overridden_entry = Map.fetch!(overridden.participants, "__entry__")

    assert inherited_entry.capabilities.text_to_speech ==
             overridden_entry.capabilities.text_to_speech

    for {plan, path} <- [{inherited, @inherited_path}, {overridden, @overridden_path}] do
      assert {:ok, decoded} = plan |> ResolvedPlanCodec.encode() |> ResolvedPlanCodec.decode()

      pinned = ConversationLanguages.pin(decoded, ["en"])
      assert {:ok, repinned} = pinned |> ResolvedPlanCodec.encode() |> ResolvedPlanCodec.decode()
      assert Map.fetch!(repinned.participants, "__entry__").opening_voice_path == path
      assert_started(repinned)

      assert {:error, %Error{details: %{"path" => ^path}}} =
               PlanStartup.opening_runtime(repinned, broken_tts_options())
    end
  end

  test "file opening and none round-trip without an entry voice, credential or worker" do
    file = %{type: "file_url", url: "https://assets.example.test/notice.wav"}

    for opening <- [file, %{type: "none"}] do
      {flow, plan} =
        compile_entry_flow(opening,
          entry_capabilities: %{text_to_speech: morse_voice()},
          receiver: :human
        )

      entry = Map.fetch!(plan.participants, "__entry__")
      assert entry.capabilities.text_to_speech == nil
      assert entry.opening_voice_path == nil

      if opening == file do
        assert entry.opening == %OpeningAudio{
                 type: :file_url,
                 text: nil,
                 url: "https://assets.example.test/notice.wav"
               }
      else
        assert entry.opening == nil
      end

      assert [] = CapabilityRequirements.credentials(flow)

      assert {:ok, decoded} = plan |> ResolvedPlanCodec.encode() |> ResolvedPlanCodec.decode()
      decoded_entry = Map.fetch!(decoded.participants, "__entry__")

      assert decoded_entry.opening == entry.opening
      assert decoded_entry.capabilities.text_to_speech == nil
      assert decoded_entry.opening_voice_path == nil

      assert {:ok, nil} = PlanStartup.opening_runtime(decoded, opening_audio: opening_settings())
      assert_started(decoded)
    end
  end

  test "a malformed decoded entry selection is rejected at the recorded path" do
    {_flow, plan} = compile_entry_flow(%{type: "text", text: "Hello."})

    assert {:ok, decoded} = plan |> ResolvedPlanCodec.encode() |> ResolvedPlanCodec.decode()
    entry = Map.fetch!(decoded.participants, "__entry__")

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

    tampered = %{
      decoded
      | participants: Map.put(decoded.participants, "__entry__", tampered_entry)
    }

    assert {:error, %Error{details: %{"path" => @inherited_path}}} =
             PlanStartup.validate(tampered, [])
  end

  defp assert_started(plan) do
    assert {:ok, room} = TestCallStartup.start_call(plan, speech_runtime: [])
    assert room.room_id == plan.room_id
  end

  defp compile_entry_flow(opening, options \\ []) do
    entry = %{type: "entry", opening: opening}

    entry =
      case Keyword.get(options, :entry_capabilities) do
        nil -> entry
        capabilities -> Map.put(entry, :capabilities, capabilities)
      end

    human = %{
      type: "human",
      connection: %{service: "web", mode: "receive", admission: "start_call"}
    }

    source = %{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "receiver"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "test:turns"},
          text_to_speech: morse_voice()
        }
      },
      participants: %{
        "__entry__" => entry,
        "caller" => human,
        "receiver" => agent_receiver(options)
      }
    }

    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "entry-codec", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: "entry-codec", revision: 1},
                 initial_variables: %{},
                 transport: %{type: "web"}
               },
               tenant_id: "tenant-codec",
               actor_id: "actor-codec"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})
    {flow, plan}
  end

  defp agent_receiver(options) do
    if Keyword.get(options, :receiver) == :human do
      %{
        type: "human",
        connection: %{service: "web", mode: "receive", admission: "start_call"}
      }
    else
      %{
        type: "agent",
        prompt: "Answer as a compact test assistant.",
        first_message: %{mode: "wait_for_input"},
        tools: %{},
        transfers: []
      }
    end
  end

  defp morse_voice do
    %{provider: "morse", model: "morse", options: %{sample_rate: 48_000}}
  end

  defp broken_tts_options do
    [
      text_to_speech: [
        providers: %{Vxpipe.Providers.MorseCode.TTSSession => [maximum_requests: 0]}
      ]
    ]
  end

  defp opening_settings do
    %Vxpipe.CallEngine.OpeningAudio.Settings{
      cache: nil,
      fetcher: {Vxpipe.CallEngine.OpeningAudio.ReqFetcher, nil},
      maximum_bytes: 1_000_000,
      maximum_duration_ms: 60_000,
      timeout_ms: 5_000
    }
  end
end
