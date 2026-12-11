defmodule Vxpipe.CallEngine.Flow.OpeningAudioCompilerTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{Flow, CallInvocation, FlowCompiler, Error}
  alias Vxpipe.CallEngine.Flow.OpeningAudio
  alias Vxpipe.CallEngine.Flow.CapabilityRequirements

  test "current plans include a default Entry for the handler" do
    input = Map.delete(current_input(), :opening_audio)
    assert {:ok, flow} = Flow.new(input, resource_id: "support", revision: 7)
    assert {:ok, plan} = FlowCompiler.compile(flow, invocation(), registries())

    assert %{kind: :entry, keypad_actions: [], wait_for_key_ms: 7000, on_no_key: :hangup} =
             entry = plan.participants["__entry__"]

    assert is_binary(entry.participant_id)
    assert Flow.Participant.transfer_allowlist(entry) == [plan.entry_receiver]
    assert entry.while_present.record_audio == :inherit
  end

  test "incoming and outgoing Entry menus compile caller transfers in keypad order" do
    input = Map.delete(current_input(), :opening_audio)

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
      assert {:ok, flow} = Flow.new(source, resource_id: "support", revision: 7)

      assert Flow.Participant.transfer_allowlist(flow.participants["__entry__"]) == [
               "reception",
               "caller"
             ]

      assert {:ok, plan} = FlowCompiler.compile(flow, invocation(), registries())
      resolved = Map.fetch!(plan.participants, "__entry__")
      assert Flow.Participant.transfer_allowlist(resolved) == ["reception", "caller"]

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

  test "current text openings pin the call's default TTS and credential even for human handlers" do
    voice = %{
      provider: "deepgram",
      model: "flux-haley-en",
      credential_name: "opening-voice",
      options: %{encoding: "linear16", sample_rate: 24_000}
    }

    input =
      current_input()
      |> put_in([:defaults, :capabilities], %{text_to_speech: voice})
      |> put_in([:participants, "reception"], %{
        type: "human",
        connection: %{service: "web", mode: "receive", admission: "start_call"}
      })

    assert {:ok, spec} = Flow.new(input, resource_id: "support", revision: 7)

    assert [{selection, ["defaults", "capabilities", "text_to_speech"]}] =
             CapabilityRequirements.credentials(spec)

    assert selection.credential_name == "opening-voice"
    assert {:ok, plan} = FlowCompiler.compile(spec, invocation(), registries())
    assert plan.opening_audio.text_to_speech == selection
    assert plan.opening_audio.text == "Notice"
    assert plan.participants["caller"].capabilities.text_to_speech == nil

    invalid = put_in(input, [:opening_audio, :text_to_speech], voice)

    assert {:error, %Error{details: %{"path" => ["opening_audio", "text_to_speech"]}}} =
             Flow.new(invalid, resource_id: "support", revision: 7)

    legacy = Map.put(input, :schema_version, "20261004.01")

    assert {:error, %Error{details: %{"path" => ["schema_version"]}}} =
             Flow.new(legacy, resource_id: "support", revision: 7)

    explicit_voice = %{provider: "morse", model: "morse"}

    assert {:error, %Error{details: %{"path" => ["schema_version"]}}} =
             Flow.new(put_in(legacy, [:opening_audio, :text_to_speech], explicit_voice),
               resource_id: "support",
               revision: 7
             )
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
      |> Map.delete(:opening_audio)
      |> put_in([:defaults, :capabilities], %{text_to_speech: voice})
      |> put_in([:participants, "reception"], human)
      |> put_in([:participants, "support"], put_in(human, [:connection, :admission], "transfer"))
      |> put_in([:participants, "__entry__"], %{
        type: "entry",
        keypad_actions: %{
          caller: %{"1" => %{type: "transfer", participant: "support"}}
        }
      })

    assert {:ok, flow} = Flow.new(source, resource_id: "support", revision: 7)

    assert [{selection, ["defaults", "capabilities", "text_to_speech"]}] =
             CapabilityRequirements.credentials(flow)

    assert {:ok, plan} = FlowCompiler.compile(flow, invocation(), registries())
    assert plan.participants["support"].capabilities.text_to_speech == selection
    assert is_nil(plan.participants["__entry__"].capabilities.text_to_speech)
  end

  test "an STS call default prevents text openings even with a default TTS and only human participants" do
    speech = %{provider: "morse", model: "morse"}

    source =
      current_input()
      |> put_in([:defaults, :capabilities], %{speech_to_speech: speech, text_to_speech: speech})
      |> put_in([:participants, "reception"], current_input().participants["caller"])

    assert {:ok, spec} = Flow.new(source, resource_id: "support", revision: 7)

    assert {:error, %Error{details: %{"path" => ["opening_audio", "type"], "reason" => reason}}} =
             FlowCompiler.compile(spec, invocation(), registries())

    assert reason =~ "speech-to-speech"
  end

  test "current text opening drafts accept missing TTS and STS defaults but cannot execute" do
    for {capabilities, reception} <- [
          {%{
             model_inference: %{provider: "fixture", model: "test"},
             speech_to_text: %{provider: "morse", model: "morse"}
           },
           %{
             model_type: "llm",
             capabilities: %{
               model_inference: %{provider: "fixture", model: "test"},
               text_to_speech: %{provider: "morse", model: "morse"}
             }
           }},
          {%{speech_to_speech: %{provider: "morse", model: "morse"}},
           %{
             model_type: "speech_to_speech",
             capabilities: %{speech_to_speech: %{provider: "morse", model: "morse"}}
           }}
        ] do
      input =
        current_input()
        |> put_in([:defaults, :capabilities], capabilities)
        |> put_in([:participants, "reception", :capabilities], reception.capabilities)
        |> put_in([:participants, "reception", :model_type], reception.model_type)

      assert {:ok, spec} = Flow.new(input, resource_id: "support", revision: 7)

      assert {:error, %Error{details: %{"path" => ["opening_audio", "type"]}}} =
               FlowCompiler.compile(spec, invocation(), registries())

      for opening <- [nil, %{type: "file_url", url: "https://assets.example.test/notice.wav"}] do
        assert {:ok, spec} =
                 Flow.new(Map.put(input, :opening_audio, opening),
                   resource_id: "support",
                   revision: 7
                 )

        assert {:ok, plan} = FlowCompiler.compile(spec, invocation(), registries())
        assert (plan.opening_audio && plan.opening_audio.type) == (opening && :file_url)
      end
    end
  end

  test "current incoming and outgoing entry humans inherit call settings while other humans retain overrides" do
    speech = %{provider: "morse", model: "morse"}

    incoming =
      current_input()
      |> Map.delete(:opening_audio)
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
      assert {:ok, spec} = Flow.new(input, resource_id: "support", revision: 7)
      assert {:ok, plan} = FlowCompiler.compile(spec, invocation(), registries())

      assert plan.participants["caller"].capabilities.speech_to_text ==
               spec.default_capabilities.speech_to_text

      assert plan.participants["caller"].while_present.record_audio == :inherit
      assert plan.participants["support-human"].while_present.record_audio == false

      for field <- [:capabilities, :while_present] do
        source = put_in(input, [:participants, "caller", field], %{})
        path = ["participants", "caller", Atom.to_string(field)]

        assert {:error, %Error{details: %{"path" => ^path}}} =
                 Flow.new(source, resource_id: "support", revision: 7)

        assert {:error, %Error{details: %{"path" => ["schema_version"]}}} =
                 Flow.new(Map.put(source, :schema_version, "20261004.01"),
                   resource_id: "support",
                   revision: 7
                 )
      end
    end
  end

  defp current_input do
    flow_input()
    |> Map.drop([:entry_caller, :entry_receiver])
    |> Map.merge(%{
      schema_version: Flow.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "reception"},
      opening_audio: %{type: "text", text: "Notice"}
    })
  end

  test "retained 20261125.01 is rejected at the version field" do
    input =
      current_input()
      |> Map.put(:schema_version, "20261125.01")
      |> Map.delete(:opening_audio)

    assert {:error, %Error{details: %{"path" => ["schema_version"]}}} =
             Flow.new(input, resource_id: "support", revision: 7)
  end

  test "resolves the opening's default TTS selection with a human initial receiver" do
    input =
      flow_input()
      |> put_in([:participants, "reception"], %{
        type: "human",
        connection: %{service: "web", mode: "receive", admission: "start_call"}
      })
      |> put_in([:defaults, :capabilities, :text_to_speech], %{
        provider: "morse",
        model: "morse"
      })
      |> Map.put(:opening_audio, %{
        type: "text",
        text: "This call may be recorded."
      })

    assert {:ok, flow} = Flow.new(input, resource_id: "support", revision: 7)
    assert {:ok, plan} = FlowCompiler.compile(flow, invocation(), registries())
    assert plan.opening_audio.text_to_speech.provider == "morse"
    assert plan.opening_audio.text_to_speech.model == "morse"
    assert Map.fetch!(plan.participants, "reception").capabilities.text_to_speech == nil
  end

  test "text opening uses the default voice without an inline selection" do
    input =
      flow_input()
      |> put_in([:defaults, :capabilities, :text_to_speech], %{provider: "morse", model: "morse"})
      |> Map.put(:opening_audio, %{type: "text", text: "Notice"})

    assert {:ok, flow} = Flow.new(input, resource_id: "support", revision: 7)
    assert {:ok, plan} = FlowCompiler.compile(flow, invocation(), registries())
    assert plan.opening_audio.text_to_speech.provider == "morse"
  end

  test "rejects legacy, wrong-kind, and malformed opening selections without inheriting defaults" do
    for selection <- [
          "missing",
          "test-model",
          nil,
          "",
          false,
          %{provider: "fixture", model: "test"}
        ] do
      input =
        Map.put(flow_input(), :opening_audio, %{
          type: "text",
          text: "Notice",
          text_to_speech: selection
        })

      assert {:error, %Error{details: %{"path" => ["opening_audio", "text_to_speech"]}}} =
               Flow.new(input, resource_id: "support", revision: 7)
    end
  end

  test "pins supported text and HTTPS file sources into the resolved plan" do
    assert Flow.schema_version() == "20261128.01"

    for {input, expected} <- [
          {%{
             type: "text",
             text: "This call may be recorded."
           },
           %OpeningAudio{
             type: :text,
             text: "This call may be recorded.",
             url: nil,
             text_to_speech: nil
           }},
          {%{type: "file_url", url: "https://assets.example.test/opening.wav"},
           %OpeningAudio{
             type: :file_url,
             text: nil,
             url: "https://assets.example.test/opening.wav"
           }}
        ] do
      assert {:ok, flow} =
               flow_input()
               |> Map.put(:opening_audio, input)
               |> Flow.new(resource_id: "support", revision: 7)

      assert flow.opening_audio == expected
      assert {:ok, plan} = FlowCompiler.compile(flow, invocation(), registries())
      assert plan.opening_audio.type == expected.type
      assert plan.opening_audio.text == expected.text
      assert plan.opening_audio.url == expected.url
    end
  end

  test "omission adds no opening audio and malformed sources fail at their exact path" do
    assert {:ok, flow} =
             Flow.new(flow_input(), resource_id: "support", revision: 7)

    assert flow.opening_audio == nil

    for {opening_audio, path} <- [
          {%{type: "text", text: ""}, ["opening_audio", "text"]},
          {%{type: "text", text: "hello", url: "https://example.test/a.wav"},
           ["opening_audio", "url"]},
          {%{type: "file_url", url: "http://example.test/a.wav"}, ["opening_audio", "url"]},
          {%{type: "file_url", url: "https://user@example.test/a.wav"}, ["opening_audio", "url"]},
          {%{type: "file_url", url: "https://example.test/a.wav#part"}, ["opening_audio", "url"]},
          {%{
             type: "file_url",
             url: "https://example.test/a.wav",
             text_to_speech: %{provider: "morse", model: "morse"}
           }, ["opening_audio", "text_to_speech"]},
          {%{type: "unknown", text: "hello"}, ["opening_audio", "type"]}
        ] do
      assert {:error, %Error{code: :invalid_flow, details: %{"path" => ^path}}} =
               flow_input()
               |> Map.put(:opening_audio, opening_audio)
               |> Flow.new(resource_id: "support", revision: 7)
    end
  end

  defp flow_input do
    %{
      schema_version: Flow.schema_version(),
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
