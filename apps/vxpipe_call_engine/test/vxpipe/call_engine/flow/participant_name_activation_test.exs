defmodule Vxpipe.CallEngine.Flow.ParticipantNameActivationTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{CallInvocation, FlowDefinition, FlowDefinitionCompiler}
  alias Vxpipe.CallEngine.PlanStartup.{AgentActivation, SpeechToSpeechActivation}
  alias Vxpipe.CallEngine.TestAgentRuntimeModelProvider

  @schema_version "20261128.01"

  test "compiled mention reaches text activation instructions" do
    prompt = "Transfer to @Billing desk."
    {start, len} = :binary.match(prompt, "@Billing desk")

    input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :prompt_mentions], [
        %{
          "start" => start,
          "end" => start + len,
          "text" => "@Billing desk",
          "kind" => "participant",
          "participant_ref" => "billing"
        }
      ])
      |> put_in([:participants, "reception", :transfers], ["billing"])
      |> put_in([:participants, "billing"], %{
        type: "agent",
        prompt: "Help with billing.",
        name: "Billing desk",
        transfers: []
      })

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})
    assert plan.participants["reception"].prompt == "Transfer to billing."

    receiver = plan.participants["reception"]
    assert {:ok, activation} = AgentActivation.new(plan, receiver, activation_options())
    assert Keyword.fetch!(activation, :system_prompt) == "Transfer to billing."
  end

  test "compiled mention reaches native speech activation instructions" do
    prompt = "Transfer to @Billing desk."
    {start, len} = :binary.match(prompt, "@Billing desk")

    input =
      speech_input()
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :prompt_mentions], [
        %{
          "start" => start,
          "end" => start + len,
          "text" => "@Billing desk",
          "kind" => "participant",
          "participant_ref" => "billing"
        }
      ])
      |> put_in([:participants, "reception", :transfers], ["billing"])
      |> put_in([:participants, "billing"], %{
        type: "agent",
        model_type: "speech_to_speech",
        capabilities: %{speech_to_speech: %{provider: "morse", model: "morse"}},
        prompt: "Help with billing.",
        name: "Billing desk",
        transfers: []
      })

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})
    assert plan.participants["reception"].prompt == "Transfer to billing."

    receiver = plan.participants["reception"]

    assert {:ok, activation, _registry} =
             SpeechToSpeechActivation.resolve(plan, receiver, validation_options())

    assert activation.system_prompt =~ "Transfer to billing."
    assert :erlang.external_size({activation.system_prompt, activation.tools}) <= 131_072
  end

  test "legacy prompt without mentions reaches both activations verbatim" do
    assert {:ok, flow} = FlowDefinition.new(flow_input(), resource_id: "support", revision: 1)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})
    assert plan.participants["reception"].prompt == "Answer clearly."

    receiver = plan.participants["reception"]
    assert {:ok, activation} = AgentActivation.new(plan, receiver, activation_options())
    assert Keyword.fetch!(activation, :system_prompt) == "Answer clearly."

    assert {:ok, speech, _registry} =
             SpeechToSpeechActivation.resolve(plan, receiver, validation_options())

    assert speech.system_prompt =~ "Answer clearly."
  end

  defp flow_input do
    %{
      schema_version: @schema_version,
      incoming_call: %{caller: "caller", handled_by: "reception"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "default"},
          text_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "reception" => %{type: "agent", prompt: "Answer clearly.", transfers: []}
      }
    }
  end

  defp speech_input do
    %{
      schema_version: @schema_version,
      incoming_call: %{caller: "caller", handled_by: "reception"},
      defaults: %{
        model_type: "speech_to_speech",
        capabilities: %{speech_to_speech: %{provider: "morse", model: "morse"}}
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "reception" => %{
          type: "agent",
          model_type: "speech_to_speech",
          capabilities: %{speech_to_speech: %{provider: "morse", model: "morse"}},
          prompt: "Answer clearly.",
          transfers: []
        }
      }
    }
  end

  defp invocation do
    {:ok, invocation} =
      CallInvocation.new(
        %{flow: %{id: "support", revision: 1}, initial_variables: %{}, transport: %{type: "web"}},
        tenant_id: "tenant-demo",
        actor_id: "actor-demo"
      )

    invocation
  end

  defp activation_options do
    settings =
      Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)
      |> Keyword.fetch!(:agent_runtime)
      |> Keyword.put(:fixture, {TestAgentRuntimeModelProvider, [owner: self()]})

    [
      owner: self(),
      agent_runtime: settings,
      agent_request_options: [],
      speech_to_text: [providers: %{}],
      text_to_speech: [providers: %{}]
    ]
  end

  defp validation_options do
    [
      validation_only: true,
      agent_runtime: [fixture: {TestAgentRuntimeModelProvider, [owner: self()]}]
    ]
  end
end
