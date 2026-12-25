defmodule Vxpipe.CallEngine.Flow.PromptToolAvailabilityTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{Error, FlowDefinition, FlowDefinitionCompiler}
  alias Vxpipe.CallEngine.CallVariables.Binding, as: VariablesBinding
  import Vxpipe.CallEngine.Test.PromptMentionFixtures

  test "an idle alias can be mentioned by a text agent but not one inheriting speech" do
    target = %{type: "platform", tool: "idle"}

    mention = %{
      kind: "tool",
      text: "@tool:wait",
      start: 0,
      end: 10,
      tool_ref: "wait",
      target: target
    }

    text =
      flow_input()
      |> put_in([:participants, "reception", :prompt], mention.text)
      |> put_in([:participants, "reception", :prompt_mentions], [mention])
      |> put_in([:participants, "reception", :tools], %{"wait" => target})

    both_paths =
      put_in(text, [:defaults, :capabilities, :speech_to_speech], %{
        provider: "morse",
        model: "morse"
      })

    speech = put_in(both_paths, [:defaults, :model_type], "speech_to_speech")

    opts = [resource_id: "support", revision: 1]
    assert {:ok, _} = FlowDefinition.new(both_paths, opts)

    assert {:error,
            %Error{details: %{"path" => ["participants", "reception", "prompt_mentions", "0"]}}} =
             FlowDefinition.new(speech, opts)

    assert {:ok, _} =
             FlowDefinition.new(
               put_in(speech, [:participants, "reception", :prompt_mentions], []),
               opts
             )

    # A previously parsed plan still undergoes the registration check at compile time.
    {:ok, text_flow} = FlowDefinition.new(both_paths, opts)

    {:ok, speech_base} =
      FlowDefinition.new(put_in(speech, [:participants, "reception", :prompt_mentions], []), opts)

    forged = %{text_flow | default_model_type: speech_base.default_model_type}

    assert {:error,
            %Error{
              code: :flow_resolution_failed,
              details: %{"path" => ["participants", "reception", "prompt_mentions", "0"]}
            }} =
             FlowDefinitionCompiler.compile(forged, invocation(), %{host_tools: %{}})
  end

  test "variable mentions follow permission-derived actions exposed by Binding" do
    read_prompt = "Check @tool:read_variables."
    {rs, rl} = mention_range(read_prompt, "@tool:read_variables")

    read_mentions = [
      %{
        "start" => rs,
        "end" => rs + rl,
        "text" => "@tool:read_variables",
        "kind" => "tool",
        "tool_ref" => "read_variables",
        "target" => %{"type" => "call_variable", "tool" => "read_variables"}
      }
    ]

    read_input = variable_flow_input(read_prompt, read_mentions)
    assert {:ok, read_flow} = FlowDefinition.new(read_input, resource_id: "support", revision: 1)

    read_grants = read_flow.participants["reception"].variable_permissions.grants
    read_names = read_grants |> VariablesBinding.actions() |> Enum.map(& &1.definition().name)

    assert read_names == ["read_variables"]

    assert {:ok, read_plan} =
             FlowDefinitionCompiler.compile(read_flow, invocation(), %{host_tools: %{}})

    assert read_plan.participants["reception"].prompt == "Check read_variables."

    update_prompt = "Set @tool:update_variables."
    {us, ul} = mention_range(update_prompt, "@tool:update_variables")

    update_mentions = [
      %{
        "start" => us,
        "end" => us + ul,
        "text" => "@tool:update_variables",
        "kind" => "tool",
        "tool_ref" => "update_variables",
        "target" => %{"type" => "call_variable", "tool" => "update_variables"}
      }
    ]

    # Read-only grants do not expose update actions.
    denied_input = variable_flow_input(update_prompt, update_mentions)

    assert {:error, %Error{details: %{"path" => denied_path}}} =
             FlowDefinition.new(denied_input, resource_id: "support", revision: 1)

    assert denied_path == ["participants", "reception", "prompt_mentions", "0"]

    # Read-write grants expose update actions through Binding.
    allowed_input =
      denied_input
      |> put_in([:participants, "reception", :variable_permissions], %{
        "case" => ["read", "write"]
      })

    assert {:ok, allowed_flow} =
             FlowDefinition.new(allowed_input, resource_id: "support", revision: 1)

    allowed_grants = allowed_flow.participants["reception"].variable_permissions.grants

    allowed_names =
      allowed_grants
      |> VariablesBinding.actions()
      |> Enum.map(& &1.definition().name)
      |> Enum.sort()

    assert allowed_names == ["read_variables", "update_variable", "update_variables"]

    assert {:ok, allowed_plan} =
             FlowDefinitionCompiler.compile(allowed_flow, invocation(), %{host_tools: %{}})

    assert allowed_plan.participants["reception"].prompt == "Set update_variables."
  end
end
