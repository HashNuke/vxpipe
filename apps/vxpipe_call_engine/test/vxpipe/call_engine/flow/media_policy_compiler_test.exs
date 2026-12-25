defmodule Vxpipe.CallEngine.Flow.MediaPolicyCompilerTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.FlowDefinition
  alias Vxpipe.CallEngine.Flow.MediaPolicy
  alias Vxpipe.CallEngine.CallInvocation
  alias Vxpipe.CallEngine.FlowDefinitionCompiler
  alias Vxpipe.CallEngine.Error
  alias Vxpipe.CallEngine.ResolvedCallPlan.MediaPolicy, as: ResolvedMediaPolicy

  @schema_version FlowDefinition.schema_version()

  test "preserves omitted fields and explicit empty route maps" do
    input =
      flow_input()
      |> Map.put(:media_policy, %{audio_routes: %{}})
      |> put_in(
        [:participants, "specialist", :while_present],
        %{transcript_routes: %{}, record_audio: false}
      )

    assert {:ok, flow} =
             FlowDefinition.new(input, resource_id: "support", revision: 8)

    assert {:ok, ^flow} =
             input
             |> JSON.encode!()
             |> FlowDefinition.from_json(resource_id: "support", revision: 8)

    assert %MediaPolicy{
             audio_routes: %{},
             transcript_routes: :inherit,
             record_audio: false,
             save_transcripts: :inherit
           } = flow.media_policy

    assert %MediaPolicy{
             audio_routes: :inherit,
             transcript_routes: %{},
             record_audio: false,
             save_transcripts: :inherit
           } = flow.participants["specialist"].while_present

    assert %MediaPolicy{
             audio_routes: :inherit,
             transcript_routes: :inherit,
             record_audio: :inherit,
             save_transcripts: :inherit
           } = flow.participants["caller"].while_present
  end

  test "compiles direct flow-key routes to immutable runtime participant identities" do
    input =
      flow_input()
      |> Map.put(:media_policy, %{
        audio_routes: %{
          "caller" => ["reception"],
          "reception" => ["caller"]
        },
        transcript_routes: %{
          "caller" => ["caller", "reception"]
        },
        record_audio: true,
        save_transcripts: true
      })
      |> put_in(
        [:participants, "specialist", :while_present],
        %{
          audio_routes: %{
            "caller" => ["specialist"],
            "specialist" => ["caller"]
          },
          transcript_routes: %{
            "caller" => ["caller", "specialist"],
            "specialist" => ["caller", "specialist"]
          },
          record_audio: false,
          save_transcripts: false
        }
      )

    assert {:ok, flow} =
             FlowDefinition.new(input, resource_id: "support", revision: 8)

    assert {:ok, invocation} =
             CallInvocation.new(invocation_input(),
               tenant_id: "tenant-demo",
               actor_id: "actor-demo"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, registries())

    caller_id = plan.participants["caller"].participant_id
    reception_id = plan.participants["reception"].participant_id
    specialist_id = plan.participants["specialist"].participant_id

    assert %ResolvedMediaPolicy{
             audio_routes: audio_routes,
             transcript_routes: transcript_routes,
             record_audio: true,
             save_transcripts: true
           } = plan.media_policy

    assert audio_routes == %{
             caller_id => MapSet.new([reception_id]),
             reception_id => MapSet.new([caller_id])
           }

    assert transcript_routes == %{
             caller_id => MapSet.new([caller_id, reception_id])
           }

    assert %ResolvedMediaPolicy{
             audio_routes: specialist_audio_routes,
             transcript_routes: specialist_transcript_routes,
             record_audio: false,
             save_transcripts: false
           } = plan.participants["specialist"].while_present

    assert specialist_audio_routes == %{
             caller_id => MapSet.new([specialist_id]),
             specialist_id => MapSet.new([caller_id])
           }

    assert specialist_transcript_routes == %{
             caller_id => MapSet.new([caller_id, specialist_id]),
             specialist_id => MapSet.new([caller_id, specialist_id])
           }
  end

  test "rejects malformed policies and unknown participant references at their exact paths" do
    cases = [
      {Map.put(flow_input(), :media_policy, nil), ["media_policy"]},
      {Map.put(flow_input(), :media_policy, %{unknown: true}), ["media_policy", "unknown"]},
      {Map.put(flow_input(), :media_policy, %{audio_routes: []}),
       ["media_policy", "audio_routes"]},
      {Map.put(flow_input(), :media_policy, %{audio_routes: %{"caller" => "reception"}}),
       ["media_policy", "audio_routes", "caller"]},
      {Map.put(flow_input(), :media_policy, %{
         audio_routes: %{"caller" => ["reception", "reception"]}
       }), ["media_policy", "audio_routes", "caller", "1"]},
      {Map.put(flow_input(), :media_policy, %{audio_routes: %{"missing" => []}}),
       ["media_policy", "audio_routes", "missing"]},
      {Map.put(flow_input(), :media_policy, %{
         transcript_routes: %{"caller" => ["missing"]}
       }), ["media_policy", "transcript_routes", "caller", "0"]},
      {Map.put(flow_input(), :media_policy, %{record_audio: "false"}),
       ["media_policy", "record_audio"]},
      {put_in(
         flow_input(),
         [:participants, "specialist", :while_present],
         %{save_transcripts: 0}
       ), ["participants", "specialist", "while_present", "save_transcripts"]}
    ]

    for {input, path} <- cases do
      assert {:error,
              %Error{
                code: :invalid_flow,
                details: %{"path" => ^path}
              }} = FlowDefinition.new(input, resource_id: "support", revision: 8)
    end
  end

  test "compiler rejects a forged media policy instead of trusting constructed structs" do
    assert {:ok, flow} =
             FlowDefinition.new(flow_input(), resource_id: "support", revision: 8)

    forged_policy = %{flow.media_policy | record_audio: :enabled}
    forged_flow = %{flow | media_policy: forged_policy}

    assert {:ok, invocation} =
             CallInvocation.new(invocation_input(),
               tenant_id: "tenant-demo",
               actor_id: "actor-demo"
             )

    assert {:error,
            %Error{
              code: :flow_resolution_failed,
              details: %{"path" => ["media_policy"]}
            }} = FlowDefinitionCompiler.compile(forged_flow, invocation, registries())
  end

  defp flow_input do
    %{
      schema_version: @schema_version,
      incoming_call: %{caller: "caller", handled_by: "reception"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "test:scripted"},
          text_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => human_participant(),
        "reception" => %{
          type: "agent",
          prompt: "Answer clearly."
        },
        "specialist" => human_participant()
      }
    }
  end

  defp human_participant do
    %{
      type: "human",
      connection: %{
        service: "web",
        mode: "receive",
        admission: "start_call"
      }
    }
  end

  defp invocation_input do
    %{
      flow: %{id: "support", revision: 8},
      initial_variables: %{},
      transport: %{type: "web"}
    }
  end

  defp registries do
    %{
      host_tools: %{}
    }
  end
end
