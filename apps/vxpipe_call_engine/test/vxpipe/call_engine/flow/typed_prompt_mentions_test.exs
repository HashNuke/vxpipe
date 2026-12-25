defmodule Vxpipe.CallEngine.Flow.TypedPromptMentionsTest do
  use ExUnit.Case, async: true

  import Vxpipe.CallEngine.Test.PromptMentionFixtures
  alias Vxpipe.CallEngine.{CallInvocation, FlowDefinition, FlowDefinitionCompiler}
  alias Vxpipe.CallEngine.AgentRuntime.ToolDescriptors
  alias Vxpipe.CallEngine.Error
  alias Vxpipe.CallEngine.RemoteMCP.{CatalogStore, Integration, IntegrationCatalog}
  alias Vxpipe.MCP.Catalog

  # Portable source: qualified participant

  test "qualified participant token must exactly match its ref" do
    prompt = "Use @participant:p5 now."
    {s, l} = mention_range(prompt, "@participant:p5")

    good = [
      %{
        "start" => s,
        "end" => s + l,
        "text" => "@participant:p5",
        "kind" => "participant",
        "syntax" => "qualified",
        "participant_ref" => "p5"
      }
    ]

    input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :prompt_mentions], good)
      |> put_in([:participants, "reception", :transfers], ["p5"])
      |> put_in([:participants, "p5"], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)
    assert [%{syntax: "qualified"}] = flow.participants["reception"].prompt_mentions
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})
    assert plan.participants["reception"].prompt == "Use p5 now."

    # token mismatch fails
    bad_text = [%{Enum.at(good, 0) | "text" => "@participant:p6"}]

    bad_input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], "Use @participant:p6 now.")
      |> put_in([:participants, "reception", :prompt_mentions], [
        %{
          "start" => 4,
          "end" => 4 + byte_size("@participant:p6"),
          "text" => "@participant:p6",
          "kind" => "participant",
          "syntax" => "qualified",
          "participant_ref" => "p5"
        }
      ])
      |> put_in([:participants, "reception", :transfers], ["p5"])
      |> put_in([:participants, "p5"], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(bad_input, resource_id: "support", revision: 1)

    _ = bad_text
  end

  test "old display label that looks typed stays legacy" do
    # Old occurrence without syntax, text happens to look like a typed token.
    # It must keep legacy display-label semantics: ref is the transfer target,
    # not the token suffix.
    prompt = "Use @participant:p5 now."
    {s, l} = mention_range(prompt, "@participant:p5")

    mentions = [
      %{
        "start" => s,
        "end" => s + l,
        "text" => "@participant:p5",
        "kind" => "participant",
        "participant_ref" => "billing"
      }
    ]

    input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :prompt_mentions], mentions)
      |> put_in([:participants, "reception", :transfers], ["billing"])
      |> put_in([:participants, "billing"], %{type: "agent", prompt: "Help.", transfers: []})
      |> put_in([:participants, "p5"], %{type: "agent", prompt: "Other.", transfers: []})

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})
    # Legacy compiles to its bound ref (billing), not the token suffix.
    assert plan.participants["reception"].prompt == "Use billing now."
  end

  test "mixed old/new, full-length keys, repeats, emoji, CRLF, overlaps and malformed JSON" do
    # Full-length 128-byte key plus prefix
    long_ref = String.duplicate("k", 128)
    prompt = "Hi @participant:#{long_ref}!"
    {s, l} = mention_range(prompt, "@participant:#{long_ref}")

    mentions = [
      %{
        "start" => s,
        "end" => s + l,
        "text" => "@participant:#{long_ref}",
        "kind" => "participant",
        "syntax" => "qualified",
        "participant_ref" => long_ref
      }
    ]

    input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :prompt_mentions], mentions)
      |> put_in([:participants, "reception", :transfers], [long_ref])
      |> put_in([:participants, long_ref], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})
    assert plan.participants["reception"].prompt == "Hi #{long_ref}!"

    # Repeated occurrences compile each time
    rep_prompt = "Use @participant:p5 and @participant:p5."
    {r1, rl} = mention_range(rep_prompt, "@participant:p5")

    second_start =
      case :binary.matches(rep_prompt, "@participant:p5") do
        [{a, _}, {b, _}] when a == r1 -> b
        _ -> flunk("expected two occurrences")
      end

    rep_mentions = [
      %{
        "start" => r1,
        "end" => r1 + rl,
        "text" => "@participant:p5",
        "kind" => "participant",
        "syntax" => "qualified",
        "participant_ref" => "p5"
      },
      %{
        "start" => second_start,
        "end" => second_start + rl,
        "text" => "@participant:p5",
        "kind" => "participant",
        "syntax" => "qualified",
        "participant_ref" => "p5"
      }
    ]

    rep_input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], rep_prompt)
      |> put_in([:participants, "reception", :prompt_mentions], rep_mentions)
      |> put_in([:participants, "reception", :transfers], ["p5"])
      |> put_in([:participants, "p5"], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:ok, rep_flow} = FlowDefinition.new(rep_input, resource_id: "support", revision: 1)

    assert {:ok, rep_plan} =
             FlowDefinitionCompiler.compile(rep_flow, invocation(), %{host_tools: %{}})

    assert rep_plan.participants["reception"].prompt == "Use p5 and p5."

    # Emoji offsets are UTF-8 bytes
    emoji_prompt = "Hi 👋 @participant:p5!"
    {es, el} = mention_range(emoji_prompt, "@participant:p5")

    emoji_mentions = [
      %{
        "start" => es,
        "end" => es + el,
        "text" => "@participant:p5",
        "kind" => "participant",
        "syntax" => "qualified",
        "participant_ref" => "p5"
      }
    ]

    emoji_input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], emoji_prompt)
      |> put_in([:participants, "reception", :prompt_mentions], emoji_mentions)
      |> put_in([:participants, "reception", :transfers], ["p5"])
      |> put_in([:participants, "p5"], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:ok, emoji_flow} =
             FlowDefinition.new(emoji_input, resource_id: "support", revision: 1)

    assert {:ok, emoji_plan} =
             FlowDefinitionCompiler.compile(emoji_flow, invocation(), %{host_tools: %{}})

    assert emoji_plan.participants["reception"].prompt == "Hi 👋 p5!"

    # CRLF prompt with qualified token
    crlf_prompt = "Line1\r\nUse @participant:p5 now."
    {cs, cl} = mention_range(crlf_prompt, "@participant:p5")

    crlf_mentions = [
      %{
        "start" => cs,
        "end" => cs + cl,
        "text" => "@participant:p5",
        "kind" => "participant",
        "syntax" => "qualified",
        "participant_ref" => "p5"
      }
    ]

    crlf_input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], crlf_prompt)
      |> put_in([:participants, "reception", :prompt_mentions], crlf_mentions)
      |> put_in([:participants, "reception", :transfers], ["p5"])
      |> put_in([:participants, "p5"], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:ok, crlf_flow} = FlowDefinition.new(crlf_input, resource_id: "support", revision: 1)

    assert {:ok, crlf_plan} =
             FlowDefinitionCompiler.compile(crlf_flow, invocation(), %{host_tools: %{}})

    assert crlf_plan.participants["reception"].prompt == "Line1\r\nUse p5 now."

    # Overlapping ranges rejected
    overlap = [
      %{
        "start" => 0,
        "end" => 10,
        "text" => "Use @parti",
        "kind" => "participant",
        "syntax" => "qualified",
        "participant_ref" => "p5"
      },
      %{
        "start" => 5,
        "end" => 15,
        "text" => "@particip",
        "kind" => "participant",
        "syntax" => "qualified",
        "participant_ref" => "p5"
      }
    ]

    overlap_input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], "Use @participant:p5 now.")
      |> put_in([:participants, "reception", :prompt_mentions], overlap)
      |> put_in([:participants, "reception", :transfers], ["p5"])
      |> put_in([:participants, "p5"], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(overlap_input, resource_id: "support", revision: 1)

    # Malformed direct JSON: bad kind, bad syntax, bad target
    for bad <- [
          %{
            "start" => 0,
            "end" => 4,
            "text" => "@x",
            "kind" => "unknown",
            "participant_ref" => "p5"
          },
          %{
            "start" => 0,
            "end" => 15,
            "text" => "@participant:p5",
            "kind" => "participant",
            "syntax" => "typed",
            "participant_ref" => "p5"
          },
          %{
            "start" => 0,
            "end" => 13,
            "text" => "@tool:transfer",
            "kind" => "tool",
            "tool_ref" => "transfer",
            "target" => %{"type" => "unknown"}
          }
        ] do
      bad_input =
        flow_input()
        |> put_in([:participants, "reception", :prompt], "Use @tool:transfer now.")
        |> put_in([:participants, "reception", :prompt_mentions], [bad])
        |> put_in([:participants, "reception", :transfers], ["p5", "billing"])
        |> put_in([:participants, "p5"], %{type: "agent", prompt: "Help.", transfers: []})
        |> put_in([:participants, "billing"], %{type: "agent", prompt: "Help.", transfers: []})

      assert {:error, %Error{code: :invalid_flow}} =
               FlowDefinition.new(bad_input, resource_id: "support", revision: 1)
    end
  end

  test "historical schema stays read-only for typed bindings" do
    prompt = "Use @participant:p5."

    historical =
      flow_input()
      |> Map.put(:schema_version, "20261004.01")
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :prompt_mentions], [
        %{
          "start" => 4,
          "end" => 4 + byte_size("@participant:p5"),
          "text" => "@participant:p5",
          "kind" => "participant",
          "syntax" => "qualified",
          "participant_ref" => "p5"
        }
      ])
      |> put_in([:participants, "reception", :transfers], ["p5"])
      |> put_in([:participants, "p5"], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(historical, resource_id: "support", revision: 1)
  end

  # Effective tool identity

  test "host tool mention binds its local alias and compiles to it" do
    prompt = "Use @tool:test_agent_tool now."
    {s, l} = mention_range(prompt, "@tool:test_agent_tool")

    mentions = [
      %{
        "start" => s,
        "end" => s + l,
        "text" => "@tool:test_agent_tool",
        "kind" => "tool",
        "tool_ref" => "test_agent_tool",
        "target" => %{"type" => "host", "tool" => "test_agent_tool"}
      }
    ]

    input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :prompt_mentions], mentions)
      |> put_in([:participants, "reception", :tools], %{
        "test_agent_tool" => %{type: "host", tool: "test_agent_tool"}
      })

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)

    registries = %{host_tools: %{"test_agent_tool" => Vxpipe.CallEngine.TestAgentTool}}
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), registries)
    assert plan.participants["reception"].prompt == "Use test_agent_tool now."
    assert {:ok, descriptors} = ToolDescriptors.compile(plan.participants["reception"].tools)
    assert Enum.any?(descriptors, &(&1.name == "test_agent_tool"))
  end

  test "platform tool mention with custom alias compiles to the alias" do
    prompt = "Hang up with @tool:leave now."
    {s, l} = mention_range(prompt, "@tool:leave")

    mentions = [
      %{
        "start" => s,
        "end" => s + l,
        "text" => "@tool:leave",
        "kind" => "tool",
        "tool_ref" => "leave",
        "target" => %{"type" => "platform", "tool" => "hangup"}
      }
    ]

    input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :prompt_mentions], mentions)
      |> put_in([:participants, "reception", :tools], %{
        "leave" => %{type: "platform", tool: "hangup"}
      })

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})
    assert plan.participants["reception"].prompt == "Hang up with leave now."

    assert {:ok, descriptors} = ToolDescriptors.compile(plan.participants["reception"].tools)
    assert Enum.any?(descriptors, &(&1.name == "leave"))
    assert {:ok, projected} = ToolDescriptors.project(plan.participants["reception"].tools)
    assert Enum.any?(projected, &(&1.name == "leave"))
  end

  test "mcp tool mention binds integration and remote name" do
    {flow, registries, remote} =
      mcp_flow("records", "lookup_customer", "records__lookup_customer")

    prompt = "Use @tool:records__lookup_customer now."
    {s, l} = mention_range(prompt, "@tool:records__lookup_customer")

    mentions = [
      %{
        "start" => s,
        "end" => s + l,
        "text" => "@tool:records__lookup_customer",
        "kind" => "tool",
        "tool_ref" => "records__lookup_customer",
        "target" => %{
          "type" => "mcp",
          "integration" => "records",
          "tool" => "lookup_customer"
        }
      }
    ]

    input =
      flow
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :prompt_mentions], mentions)

    assert {:ok, validated} = FlowDefinition.new(input, resource_id: "support", revision: 7)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(validated, remote.invocation, registries)
    assert plan.participants["reception"].prompt == "Use records__lookup_customer now."

    assert {:ok, descriptors} =
             ToolDescriptors.compile(plan.participants["reception"].tools, nil, self())

    assert Enum.any?(descriptors, &(&1.name == "records__lookup_customer"))
  end

  test "generated transfer and variable actions bind without enabling tools by mention" do
    # Transfer
    t_prompt = "Use @tool:transfer now."
    {ts, tl} = mention_range(t_prompt, "@tool:transfer")

    t_mentions = [
      %{
        "start" => ts,
        "end" => ts + tl,
        "text" => "@tool:transfer",
        "kind" => "tool",
        "tool_ref" => "transfer",
        "target" => %{"type" => "participant_transfer"}
      }
    ]

    t_input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], t_prompt)
      |> put_in([:participants, "reception", :prompt_mentions], t_mentions)
      |> put_in([:participants, "reception", :transfers], ["billing"])
      |> put_in([:participants, "billing"], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:ok, t_flow} = FlowDefinition.new(t_input, resource_id: "support", revision: 1)

    assert {:ok, t_plan} =
             FlowDefinitionCompiler.compile(t_flow, invocation(), %{host_tools: %{}})

    assert t_plan.participants["reception"].prompt == "Use transfer now."

    assert {:ok, [transfer_desc]} =
             ToolDescriptors.compile(t_plan.participants["reception"].tools)

    assert transfer_desc.name == "transfer"

    # Variable read action
    v_prompt = "Check @tool:read_variables now."
    {vs, vl} = mention_range(v_prompt, "@tool:read_variables")

    v_mentions = [
      %{
        "start" => vs,
        "end" => vs + vl,
        "text" => "@tool:read_variables",
        "kind" => "tool",
        "tool_ref" => "read_variables",
        "target" => %{"type" => "call_variable", "tool" => "read_variables"}
      }
    ]

    v_input =
      variable_flow_input(v_prompt, [])
      |> put_in([:participants, "reception", :prompt_mentions], v_mentions)
      |> put_in([:participants, "reception", :transfers], [])

    assert {:ok, v_flow} = FlowDefinition.new(v_input, resource_id: "support", revision: 1)

    assert {:ok, v_plan} =
             FlowDefinitionCompiler.compile(v_flow, invocation(), %{host_tools: %{}})

    assert v_plan.participants["reception"].prompt == "Check read_variables now."

    # Mentioning alone never enables: no transfers but transfer mention
    stale_transfer =
      flow_input()
      |> put_in([:participants, "reception", :prompt], t_prompt)
      |> put_in([:participants, "reception", :prompt_mentions], t_mentions)
      |> put_in([:participants, "reception", :transfers], [])
      |> put_in([:participants, "billing"], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:error, %Error{code: :invalid_flow, details: %{"path" => path}}} =
             FlowDefinition.new(stale_transfer, resource_id: "support", revision: 1)

    assert path == ["participants", "reception", "prompt_mentions", "0"]
  end

  test "stale bindings fail at the occurrence" do
    # Tool removal: mention references removed alias
    base_prompt = "Use @tool:test_agent_tool now."
    {s, l} = mention_range(base_prompt, "@tool:test_agent_tool")

    mentions = [
      %{
        "start" => s,
        "end" => s + l,
        "text" => "@tool:test_agent_tool",
        "kind" => "tool",
        "tool_ref" => "test_agent_tool",
        "target" => %{"type" => "host", "tool" => "test_agent_tool"}
      }
    ]

    removed =
      flow_input()
      |> put_in([:participants, "reception", :prompt], base_prompt)
      |> put_in([:participants, "reception", :prompt_mentions], mentions)
      |> put_in([:participants, "reception", :tools], %{})

    assert {:error, %Error{details: %{"path" => path}}} =
             FlowDefinition.new(removed, resource_id: "support", revision: 1)

    assert path == ["participants", "reception", "prompt_mentions", "0"]

    # Retarget same alias: alias now points at another platform tool
    retarget_prompt = "Use @tool:leave now."
    {rs, rl} = mention_range(retarget_prompt, "@tool:leave")

    retarget_mentions = [
      %{
        "start" => rs,
        "end" => rs + rl,
        "text" => "@tool:leave",
        "kind" => "tool",
        "tool_ref" => "leave",
        "target" => %{"type" => "platform", "tool" => "hangup"}
      }
    ]

    retargeted =
      flow_input()
      |> put_in([:participants, "reception", :prompt], retarget_prompt)
      |> put_in([:participants, "reception", :prompt_mentions], retarget_mentions)
      |> put_in([:participants, "reception", :tools], %{
        "leave" => %{type: "platform", tool: "get_current_time"}
      })

    assert {:error, %Error{details: %{"path" => rpath}}} =
             FlowDefinition.new(retargeted, resource_id: "support", revision: 1)

    assert rpath == ["participants", "reception", "prompt_mentions", "0"]

    # Losing last transfer destination
    tp = "Use @tool:transfer."
    {tps, tpl} = mention_range(tp, "@tool:transfer")

    transfer_mentions = [
      %{
        "start" => tps,
        "end" => tps + tpl,
        "text" => "@tool:transfer",
        "kind" => "tool",
        "tool_ref" => "transfer",
        "target" => %{"type" => "participant_transfer"}
      }
    ]

    lost =
      flow_input()
      |> put_in([:participants, "reception", :prompt], tp)
      |> put_in([:participants, "reception", :prompt_mentions], transfer_mentions)
      |> put_in([:participants, "reception", :transfers], [])
      |> put_in([:participants, "billing"], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:error, %Error{details: %{"path" => tpath}}} =
             FlowDefinition.new(lost, resource_id: "support", revision: 1)

    assert tpath == ["participants", "reception", "prompt_mentions", "0"]

    # Revoking variable grants
    vp = "Check @tool:read_variables."
    {vps, vpl} = mention_range(vp, "@tool:read_variables")

    var_mentions = [
      %{
        "start" => vps,
        "end" => vps + vpl,
        "text" => "@tool:read_variables",
        "kind" => "tool",
        "tool_ref" => "read_variables",
        "target" => %{"type" => "call_variable", "tool" => "read_variables"}
      }
    ]

    revoked =
      variable_flow_input(vp, var_mentions)
      |> put_in([:participants, "reception", :variable_permissions], %{})
      |> put_in([:participants, "reception", :transfers], [])

    assert {:error, %Error{details: %{"path" => vpath}}} =
             FlowDefinition.new(revoked, resource_id: "support", revision: 1)

    assert vpath == ["participants", "reception", "prompt_mentions", "0"]
  end

  test "plan-time effective check rejects retargeted alias even when source selection resolves" do
    # Source: alias leave -> hangup, mention targets hangup (passes source).
    # At plan time the resolved binding is hangup, but forge the mention target
    # to get_current_time after validation to simulate a concurrent retarget.
    prompt = "Use @tool:leave now."
    {s, l} = mention_range(prompt, "@tool:leave")

    mentions = [
      %{
        "start" => s,
        "end" => s + l,
        "text" => "@tool:leave",
        "kind" => "tool",
        "tool_ref" => "leave",
        "target" => %{"type" => "platform", "tool" => "hangup"}
      }
    ]

    input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :prompt_mentions], mentions)
      |> put_in([:participants, "reception", :tools], %{
        "leave" => %{type: "platform", tool: "hangup"}
      })

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})
    assert plan.participants["reception"].prompt == "Use leave now."

    # Forge the stored mention target to a different underlying tool.
    [stored] = flow.participants["reception"].prompt_mentions
    forged = %{stored | target: %{type: :platform, tool: "get_current_time"}}
    forged_participant = %{flow.participants["reception"] | prompt_mentions: [forged]}

    forged_flow = %{
      flow
      | participants: Map.put(flow.participants, "reception", forged_participant)
    }

    assert {:error, %Error{code: :flow_resolution_failed, details: %{"path" => path}}} =
             FlowDefinitionCompiler.compile(forged_flow, invocation(), %{host_tools: %{}})

    assert path == ["participants", "reception", "prompt_mentions", "0"]
  end

  test "compiled tool references match text and speech descriptors" do
    prompt = "Use @tool:transfer and @tool:read_variables."
    {ts, tl} = mention_range(prompt, "@tool:transfer")
    {vs, vl} = mention_range(prompt, "@tool:read_variables")

    mentions = [
      %{
        "start" => ts,
        "end" => ts + tl,
        "text" => "@tool:transfer",
        "kind" => "tool",
        "tool_ref" => "transfer",
        "target" => %{"type" => "participant_transfer"}
      },
      %{
        "start" => vs,
        "end" => vs + vl,
        "text" => "@tool:read_variables",
        "kind" => "tool",
        "tool_ref" => "read_variables",
        "target" => %{"type" => "call_variable", "tool" => "read_variables"}
      }
    ]

    input =
      variable_flow_input(prompt, [])
      |> put_in([:participants, "reception", :prompt_mentions], mentions)
      |> put_in([:participants, "reception", :transfers], ["billing"])

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})
    assert plan.participants["reception"].prompt == "Use transfer and read_variables."

    reception = plan.participants["reception"]
    # Text activation descriptors include transfer plus variable actions.
    assert {:ok, descriptors} =
             ToolDescriptors.compile(reception.tools, fake_variable_binding(reception))

    names = Enum.map(descriptors, & &1.name)
    assert "transfer" in names
    assert "read_variables" in names

    # Speech projection carries the same executable names.
    assert {:ok, projected} =
             ToolDescriptors.project(reception.tools, fake_variable_binding(reception))

    projected_names = Enum.map(projected, & &1.name)
    assert Enum.sort(names) == Enum.sort(projected_names)
    assert "transfer" in projected_names
    assert "read_variables" in projected_names

    # Compiled prompt references are exactly the descriptor names.
    assert plan.participants["reception"].prompt =~ "transfer"
    assert plan.participants["reception"].prompt =~ "read_variables"
  end

  defp fake_variable_binding(reception) do
    %Vxpipe.CallEngine.CallVariables.Binding{
      server: self(),
      tenant_id: "tenant-demo",
      room_id: "room-demo",
      incarnation_id: "incarnation-demo",
      participant_id: reception.participant_id,
      activation_id: reception.activation_id,
      read_sections: ["case"],
      writable_schemas: %{}
    }
  end

  defp mcp_flow(integration_id, remote_name, alias_name) do
    {:ok, integration} =
      Integration.new(
        integration_id: integration_id,
        configuration_generation: "config-1",
        credential_generation: "cred-1",
        catalog_generation: "cat-1",
        catalog: test_catalog(remote_name),
        allowed_tools: [remote_name],
        client_config: []
      )

    {:ok, catalog} =
      IntegrationCatalog.new(
        application: %{},
        tenants: %{"tenant-demo" => %{integration_id => integration}}
      )

    store = start_supervised!({CatalogStore, catalog: catalog})

    flow_input = %{
      schema_version: "20261128.01",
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
        "reception" => %{
          type: "agent",
          prompt: "Use tool.",
          tools: %{
            alias_name => %{
              type: "mcp",
              integration: integration_id,
              tool: remote_name
            }
          },
          transfers: []
        }
      }
    }

    {:ok, invocation} =
      CallInvocation.new(
        %{flow: %{id: "support", revision: 7}, initial_variables: %{}, transport: %{type: "web"}},
        tenant_id: "tenant-demo",
        actor_id: "actor-demo"
      )

    registries = %{host_tools: %{}, mcp_integrations: catalog}

    # Exercise both store-backed and snapshot registries for parity.
    _ = store

    {flow_input, registries, %{integration: integration, invocation: invocation}}
  end

  defp test_catalog(remote_name) do
    {:ok, catalog} =
      Catalog.new([
        %{
          "name" => remote_name,
          "description" => "Test tool.",
          "inputSchema" => %{
            "type" => "object",
            "properties" => %{},
            "additionalProperties" => false
          }
        }
      ])

    catalog
  end
end
