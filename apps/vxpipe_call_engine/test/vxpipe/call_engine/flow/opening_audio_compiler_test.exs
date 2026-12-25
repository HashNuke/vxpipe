defmodule Vxpipe.CallEngine.Flow.OpeningAudioCompilerTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{FlowDefinition, CallInvocation, FlowDefinitionCompiler, Error}
  alias Vxpipe.CallEngine.Flow.CapabilityRequirements

  test "current plans include a default Entry for the handler" do
    input = current_input()
    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 7)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), registries())

    assert %{kind: :entry, keypad_actions: [], wait_for_key_ms: 7000, on_no_key: :hangup} =
             entry = plan.participants["__entry__"]

    assert is_binary(entry.participant_id)
    assert Vxpipe.CallEngine.Flow.Participant.transfer_allowlist(entry) == [plan.entry_receiver]
    assert entry.while_present.record_audio == :inherit
    assert is_nil(entry.opening)
    assert is_nil(entry.capabilities.text_to_speech)
    assert is_nil(entry.opening_voice_path)
  end

  test "incoming and outgoing Entry menus compile caller transfers in keypad order" do
    input = current_input()

    outgoing =
      input
      |> Map.delete(:incoming_call)
      |> Map.put(:outgoing_call, %{callee: "caller", handled_by: "reception"})
      |> put_in([:participants, "caller", :connection], %{service: "phone", mode: "dial"})

    for source <- [input, outgoing] do
      entry = %{
        type: "entry",
        wait_for_key_ms: 1000,
        on_no_key: "handoff",
        while_present: %{record_audio: false},
        keypad_actions: %{
          caller: %{
            "#" => %{type: "transfer", participant: "reception"},
            "2" => %{type: "transfer", participant: "caller"}
          }
        }
      }

      source = put_in(source, [:participants, "__entry__"], entry)
      assert {:ok, flow} = FlowDefinition.new(source, resource_id: "support", revision: 7)

      assert Vxpipe.CallEngine.Flow.Participant.transfer_allowlist(flow.participants["__entry__"]) ==
               [
                 "reception",
                 "caller"
               ]

      assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), registries())
      resolved = Map.fetch!(plan.participants, "__entry__")

      assert Vxpipe.CallEngine.Flow.Participant.transfer_allowlist(resolved) == [
               "reception",
               "caller"
             ]

      assert Enum.map(resolved.keypad_actions, &{&1.key, &1.pressed_by}) == [
               {"2", :caller},
               {"#", :caller}
             ]

      assert resolved.wait_for_key_ms == 1000
      assert resolved.on_no_key == :handoff
      assert resolved.while_present.record_audio == false
      assert resolved.tools == %{}
      assert resolved.activation_id == nil
    end
  end

  test "a silent human-only Entry menu pins the briefing credential on its staff destination" do
    human = %{
      type: "human",
      connection: %{service: "web", mode: "receive", admission: "start_call"}
    }

    voice = %{
      provider: "deepgram",
      model: "flux-haley-en",
      credential_name: "briefing",
      options: %{encoding: "linear16", sample_rate: 24_000}
    }

    source =
      current_input()
      |> put_in([:defaults, :capabilities], %{text_to_speech: voice})
      |> put_in([:participants, "reception"], human)
      |> put_in([:participants, "support"], put_in(human, [:connection, :admission], "transfer"))
      |> put_in([:participants, "__entry__"], %{
        type: "entry",
        keypad_actions: %{
          caller: %{"1" => %{type: "transfer", participant: "support"}}
        }
      })

    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "support", revision: 7)

    assert [{selection, ["defaults", "capabilities", "text_to_speech"]}] =
             CapabilityRequirements.credentials(flow)

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), registries())
    assert plan.participants["support"].capabilities.text_to_speech == selection
    assert is_nil(plan.participants["__entry__"].capabilities.text_to_speech)
  end

  test "current incoming and outgoing entry humans inherit call settings while other humans retain overrides" do
    speech = %{provider: "morse", model: "morse"}

    incoming =
      current_input()
      |> put_in([:defaults, :capabilities, :speech_to_text], speech)

    outgoing =
      incoming
      |> Map.delete(:incoming_call)
      |> Map.put(:outgoing_call, %{callee: "caller", handled_by: "reception"})
      |> put_in([:participants, "caller", :connection], %{service: "phone", mode: "dial"})

    for input <- [incoming, outgoing] do
      human = %{
        type: "human",
        connection: %{service: "web", mode: "receive", admission: "transfer"},
        capabilities: %{speech_to_text: speech},
        while_present: %{record_audio: false}
      }

      input = put_in(input, [:participants, "support-human"], human)
      assert {:ok, spec} = FlowDefinition.new(input, resource_id: "support", revision: 7)
      assert {:ok, plan} = FlowDefinitionCompiler.compile(spec, invocation(), registries())

      assert plan.participants["caller"].capabilities.speech_to_text ==
               spec.default_capabilities.speech_to_text

      assert plan.participants["caller"].while_present.record_audio == :inherit
      assert plan.participants["support-human"].while_present.record_audio == false

      for field <- [:capabilities, :while_present] do
        source = put_in(input, [:participants, "caller", field], %{})
        path = ["participants", "caller", Atom.to_string(field)]

        assert {:error, %Error{details: %{"path" => ^path}}} =
                 FlowDefinition.new(source, resource_id: "support", revision: 7)

        assert {:error, %Error{details: %{"path" => ["schema_version"]}}} =
                 FlowDefinition.new(Map.put(source, :schema_version, "20261004.01"),
                   resource_id: "support",
                   revision: 7
                 )
      end
    end
  end

  test "retained 20261125.01 is rejected at the version field" do
    input = Map.put(current_input(), :schema_version, "20261125.01")

    assert {:error, %Error{details: %{"path" => ["schema_version"]}}} =
             FlowDefinition.new(input, resource_id: "support", revision: 7)
  end

  test "E1 entry text opening parses and none canonicalizes to absence" do
    base = flow_input()

    text_entry = %{type: "entry", opening: %{type: "text", text: "Hello"}}

    assert {:ok, flow} =
             FlowDefinition.new(put_in(base, [:participants, "__entry__"], text_entry),
               resource_id: "support",
               revision: 7
             )

    assert flow.participants["__entry__"].opening.type == :text
    assert flow.participants["__entry__"].opening.text == "Hello"

    none_entry = %{type: "entry", opening: %{type: "none"}}

    assert {:ok, none_flow} =
             FlowDefinition.new(put_in(base, [:participants, "__entry__"], none_entry),
               resource_id: "support",
               revision: 7
             )

    assert is_nil(none_flow.participants["__entry__"].opening)

    file_entry = %{
      type: "entry",
      opening: %{type: "file_url", url: "https://assets.example.test/a.wav"}
    }

    assert {:ok, file_flow} =
             FlowDefinition.new(put_in(base, [:participants, "__entry__"], file_entry),
               resource_id: "support",
               revision: 7
             )

    assert file_flow.participants["__entry__"].opening.type == :file_url
  end

  test "none opening rejects text and url like file and text reject extras" do
    base = flow_input()

    for opening <- [
          %{type: "none", text: "Hello"},
          %{type: "none", url: "https://assets.example.test/a.wav"}
        ] do
      path =
        if Map.has_key?(opening, :text),
          do: ["participants", "__entry__", "opening", "text"],
          else: ["participants", "__entry__", "opening", "url"]

      assert {:error, %Error{details: %{"path" => ^path}}} =
               FlowDefinition.new(
                 put_in(base, [:participants, "__entry__"], %{type: "entry", opening: opening}),
                 resource_id: "support",
                 revision: 7
               )
    end
  end

  test "entry opening malformed sources fail at their exact path" do
    base = flow_input()

    for {opening, path} <- [
          {%{type: "text", text: ""}, ["participants", "__entry__", "opening", "text"]},
          {%{type: "text", text: "hello", url: "https://example.test/a.wav"},
           ["participants", "__entry__", "opening", "url"]},
          {%{type: "file_url", url: "http://example.test/a.wav"},
           ["participants", "__entry__", "opening", "url"]},
          {%{type: "file_url", url: "https://user@example.test/a.wav"},
           ["participants", "__entry__", "opening", "url"]},
          {%{type: "file_url", url: "https://example.test/a.wav#part"},
           ["participants", "__entry__", "opening", "url"]},
          {%{type: "unknown", text: "hello"}, ["participants", "__entry__", "opening", "type"]}
        ] do
      assert {:error, %Error{code: :invalid_flow, details: %{"path" => ^path}}} =
               FlowDefinition.new(
                 put_in(base, [:participants, "__entry__"], %{type: "entry", opening: opening}),
                 resource_id: "support",
                 revision: 7
               )
    end

    assert {:ok, flow} = FlowDefinition.new(base, resource_id: "support", revision: 7)
    assert Map.get(flow.participants, "__entry__") == nil
  end

  test "E2 top-level opening_audio is rejected" do
    input = Map.put(flow_input(), :opening_audio, %{type: "text", text: "Notice"})

    assert {:error, %Error{details: %{"path" => ["opening_audio"]}}} =
             FlowDefinition.new(input, resource_id: "support", revision: 7)
  end

  test "E3 entry allows only text_to_speech capability" do
    base = flow_input()
    tts = %{provider: "morse", model: "morse"}

    ok_entry = %{type: "entry", capabilities: %{text_to_speech: tts}}

    assert {:ok, flow} =
             FlowDefinition.new(put_in(base, [:participants, "__entry__"], ok_entry),
               resource_id: "support",
               revision: 7
             )

    assert flow.participants["__entry__"].capabilities.text_to_speech.provider == "morse"

    bad_entry = %{
      type: "entry",
      capabilities: %{text_to_speech: tts, speech_to_text: tts}
    }

    assert {:error, %Error{}} =
             FlowDefinition.new(put_in(base, [:participants, "__entry__"], bad_entry),
               resource_id: "support",
               revision: 7
             )
  end

  test "E4-E5 text opening resolves entry voice with authored path; file and none plan no voice" do
    base = flow_input()
    tts = %{provider: "morse", model: "morse"}

    inherited =
      base
      |> put_in([:defaults, :capabilities, :text_to_speech], tts)
      |> put_in([:participants, "__entry__"], %{
        type: "entry",
        opening: %{type: "text", text: "Hi"}
      })

    assert {:ok, flow} = FlowDefinition.new(inherited, resource_id: "support", revision: 7)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), registries())
    entry = plan.participants["__entry__"]
    assert entry.opening.type == :text
    assert entry.opening.text == "Hi"
    assert entry.capabilities.text_to_speech.provider == "morse"
    assert entry.opening_voice_path == ["defaults", "capabilities", "text_to_speech"]
    refute Map.has_key?(entry.opening, :text_to_speech)
    assert CapabilityRequirements.credentials(flow) == []

    credentialed_voice = %{
      provider: "deepgram",
      model: "flux-haley-en",
      credential_name: "entry-voice",
      options: %{encoding: "linear16", sample_rate: 24_000}
    }

    credentialed_input =
      base
      |> put_in([:defaults, :capabilities, :text_to_speech], credentialed_voice)
      |> put_in([:participants, "__entry__"], %{
        type: "entry",
        opening: %{type: "text", text: "Hi"}
      })

    assert {:ok, credentialed_flow} =
             FlowDefinition.new(credentialed_input, resource_id: "support", revision: 7)

    assert [{selection, ["defaults", "capabilities", "text_to_speech"]}] =
             CapabilityRequirements.credentials(credentialed_flow)

    assert selection.credential_name == "entry-voice"

    override_tts = %{provider: "morse", model: "morse"}

    overridden =
      base
      |> put_in([:defaults, :capabilities, :text_to_speech], tts)
      |> put_in([:participants, "__entry__"], %{
        type: "entry",
        opening: %{type: "text", text: "Hi"},
        capabilities: %{text_to_speech: override_tts}
      })

    assert {:ok, oflow} = FlowDefinition.new(overridden, resource_id: "support", revision: 7)
    assert {:ok, oplan} = FlowDefinitionCompiler.compile(oflow, invocation(), registries())
    oentry = oplan.participants["__entry__"]
    assert oentry.capabilities.text_to_speech.provider == "morse"

    assert oentry.opening_voice_path == [
             "participants",
             "__entry__",
             "capabilities",
             "text_to_speech"
           ]

    file_input =
      base
      |> put_in([:defaults, :capabilities, :text_to_speech], tts)
      |> put_in([:participants, "__entry__"], %{
        type: "entry",
        opening: %{type: "file_url", url: "https://assets.example.test/a.wav"},
        capabilities: %{text_to_speech: override_tts}
      })

    assert {:ok, fflow} = FlowDefinition.new(file_input, resource_id: "support", revision: 7)
    assert fflow.participants["__entry__"].capabilities.text_to_speech.provider == "morse"
    assert {:ok, fplan} = FlowDefinitionCompiler.compile(fflow, invocation(), registries())
    fentry = fplan.participants["__entry__"]
    assert fentry.opening.type == :file_url
    assert is_nil(fentry.capabilities.text_to_speech)
    assert is_nil(fentry.opening_voice_path)
    assert CapabilityRequirements.credentials(fflow) == []

    none_input = put_in(file_input, [:participants, "__entry__", :opening], %{type: "none"})
    assert {:ok, nflow} = FlowDefinition.new(none_input, resource_id: "support", revision: 7)
    assert is_nil(nflow.participants["__entry__"].opening)
    assert {:ok, nplan} = FlowDefinitionCompiler.compile(nflow, invocation(), registries())
    nentry = nplan.participants["__entry__"]
    assert is_nil(nentry.opening)
    assert is_nil(nentry.capabilities.text_to_speech)
    assert is_nil(nentry.opening_voice_path)
  end

  test "text opening without an effective voice is a draft issue at the entry opening path" do
    base =
      flow_input()
      |> put_in([:defaults, :capabilities], %{
        speech_to_text: %{provider: "morse", model: "morse"},
        model_inference: %{provider: "fixture", model: "test"}
      })
      |> put_in([:participants, "reception"], flow_input().participants["caller"])
      |> put_in([:participants, "__entry__"], %{
        type: "entry",
        opening: %{type: "text", text: "Hi"}
      })

    assert {:ok, flow} = FlowDefinition.new(base, resource_id: "support", revision: 7)

    assert [%{details: %{"path" => ["participants", "__entry__", "opening"]}} = error] =
             CapabilityRequirements.missing_models(flow)

    assert error.details["consumer"] == "__entry__"
    assert error.details["purpose"] == "opening"
    assert error.details["reason"] =~ "Entry voice"
    assert error.details["reason"] =~ "Call settings"

    assert {:error, %Error{details: %{"path" => ["participants", "__entry__", "opening"]}}} =
             FlowDefinitionCompiler.compile(flow, invocation(), registries())
  end

  test "E8 STS defaults do not veto a spoken entry opening" do
    speech = %{provider: "morse", model: "morse"}

    source =
      flow_input()
      |> put_in([:defaults, :capabilities], %{speech_to_speech: speech, text_to_speech: speech})
      |> put_in([:participants, "__entry__"], %{
        type: "entry",
        opening: %{type: "text", text: "Hi"}
      })
      |> put_in([:participants, "reception"], flow_input().participants["caller"])

    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "support", revision: 7)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), registries())
    assert plan.participants["__entry__"].capabilities.text_to_speech.provider == "morse"
  end

  defp current_input do
    flow_input()
    |> Map.merge(%{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "reception"}
    })
  end

  defp flow_input do
    %{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "reception"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "test"},
          text_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      call_variables: %{sections: %{}},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "reception" => %{
          type: "agent",
          prompt: "Answer clearly.",
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: []
        }
      }
    }
  end

  defp invocation do
    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: "support", revision: 7},
                 initial_variables: %{},
                 transport: %{type: "web"}
               },
               tenant_id: "tenant-demo",
               actor_id: "actor-demo"
             )

    invocation
  end

  defp registries do
    %{
      host_tools: %{}
    }
  end
end
