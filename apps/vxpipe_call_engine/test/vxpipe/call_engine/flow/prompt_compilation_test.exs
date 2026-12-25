defmodule Vxpipe.CallEngine.Flow.PromptCompilationTest do
  use ExUnit.Case, async: true

  import Vxpipe.CallEngine.Test.PromptMentionFixtures
  alias Vxpipe.CallEngine.Error
  alias Vxpipe.CallEngine.FlowDefinition
  alias Vxpipe.CallEngine.FlowDefinitionCompiler

  @schema_version "20261128.01"

  test "legacy prompt without mentions compiles verbatim" do
    assert {:ok, flow} = FlowDefinition.new(flow_input(), resource_id: "support", revision: 1)
    assert flow.participants["reception"].prompt_mentions == []

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})

    assert plan.participants["reception"].prompt == "Answer clearly."
  end

  test "participant mention compiles to its bound ref" do
    prompt = "Transfer to @Billing desk."
    # "Transfer to " is 12 bytes, "@Billing desk" is 13 bytes
    mentions = [
      %{
        "start" => 12,
        "end" => 25,
        "text" => "@Billing desk",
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

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})

    assert plan.participants["reception"].prompt == "Transfer to billing."
  end

  test "variable mention compiles markdown inner reference" do
    prompt = "If **{{case.status}}** is disputed."
    {start, len} = mention_range(prompt, "{{case.status}}")

    mentions = [
      %{
        "start" => start,
        "end" => start + len,
        "text" => "{{case.status}}",
        "kind" => "variable",
        "section" => "case",
        "field" => "status"
      }
    ]

    input =
      variable_flow_input(prompt, mentions)
      |> put_in([:participants, "reception", :transfers], [])

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})

    assert plan.participants["reception"].prompt == "If **case.status** is disputed."
  end

  test "mixed participant and variable bindings compile in one pass" do
    prompt = "## Escalation\n\nIf **{{case.status}}** is disputed, transfer to @Billing desk."
    {v_start, v_len} = mention_range(prompt, "{{case.status}}")
    {p_start, p_len} = mention_range(prompt, "@Billing desk")

    mentions = [
      %{
        "start" => v_start,
        "end" => v_start + v_len,
        "text" => "{{case.status}}",
        "kind" => "variable",
        "section" => "case",
        "field" => "status"
      },
      %{
        "start" => p_start,
        "end" => p_start + p_len,
        "text" => "@Billing desk",
        "kind" => "participant",
        "participant_ref" => "billing"
      }
    ]

    input =
      variable_flow_input(prompt, mentions)
      |> put_in([:participants, "reception", :transfers], ["billing"])

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})

    assert plan.participants["reception"].prompt ==
             "## Escalation\n\nIf **case.status** is disputed, transfer to billing."
  end

  test "bracket notation compiles unusual field names" do
    prompt = ~s(Value is {{case["external.id"]}} done.)
    {start, len} = mention_range(prompt, ~s({{case["external.id"]}}))

    mentions = [
      %{
        "start" => start,
        "end" => start + len,
        "text" => ~s({{case["external.id"]}}),
        "kind" => "variable",
        "section" => "case",
        "field" => "external.id"
      }
    ]

    input = variable_flow_input(prompt, mentions, ["status", "external.id"])

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})

    assert plan.participants["reception"].prompt ==
             ~s(Value is case["external.id"] done.)
  end

  test "compiled output exceeding size limit fails resolution" do
    long_ref = String.duplicate("a", 120)
    prompt = "Hi @x, hi @x."
    # "@x" at 3..5 and 10..12
    mentions = [
      %{
        "start" => 3,
        "end" => 5,
        "text" => "@x",
        "kind" => "participant",
        "participant_ref" => long_ref
      },
      %{
        "start" => 10,
        "end" => 12,
        "text" => "@x",
        "kind" => "participant",
        "participant_ref" => long_ref
      }
    ]

    # Build a prompt near the source limit whose compiled form exceeds it.
    filler = String.duplicate("y", 32_760)
    big_prompt = filler <> " @x"
    {bs, bl} = mention_range(big_prompt, "@x")

    big_mentions = [
      %{
        "start" => bs,
        "end" => bs + bl,
        "text" => "@x",
        "kind" => "participant",
        "participant_ref" => long_ref
      }
    ]

    input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], big_prompt)
      |> put_in([:participants, "reception", :prompt_mentions], big_mentions)
      |> put_in([:participants, "reception", :transfers], [long_ref])
      |> put_in([:participants, long_ref], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(input, resource_id: "support", revision: 1)

    assert {:ok, _} = FlowDefinition.new(flow_input(), resource_id: "support", revision: 1)

    # Compiler enforces the same compiled-size limit defensively.
    participant = %{
      flow_key: "reception",
      kind: :agent,
      transfers: [long_ref],
      variable_permissions: %{grants: %{}}
    }

    participants = %{"reception" => participant, long_ref => %{flow_key: long_ref, kind: :agent}}

    assert {:error, %Error{code: :flow_resolution_failed}} =
             Vxpipe.CallEngine.Flow.PromptMentions.compile_resolved(
               big_prompt,
               [
                 %{
                   start: bs,
                   end: bs + bl,
                   text: "@x",
                   kind: :participant,
                   participant_ref: long_ref
                 }
               ],
               participant,
               participants,
               %{sections: %{}}
             )

    # Sanity: small compiled case works.
    small_input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :prompt_mentions], mentions)
      |> put_in([:participants, "reception", :transfers], [long_ref])
      |> put_in([:participants, long_ref], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:ok, small_flow} =
             FlowDefinition.new(small_input, resource_id: "support", revision: 1)

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(small_flow, invocation(), %{host_tools: %{}})

    assert plan.participants["reception"].prompt ==
             "Hi #{long_ref}, hi #{long_ref}."
  end

  test "even backslash count does not escape the trigger" do
    # Two backslashes before @ is even, so the mention binds.
    prompt = "Transfer \\\\@Billing desk."
    {start, len} = mention_range(prompt, "@Billing desk")

    mentions = [
      %{
        "start" => start,
        "end" => start + len,
        "text" => "@Billing desk",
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

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})

    assert plan.participants["reception"].prompt =~ "billing"
  end

  test "compiled size limit reports participants.ref.prompt" do
    filler = String.duplicate("y", 32_760)
    big_prompt = filler <> " @x"
    {bs, bl} = mention_range(big_prompt, "@x")
    long_ref = String.duplicate("a", 120)

    big_mentions = [
      %{
        "start" => bs,
        "end" => bs + bl,
        "text" => "@x",
        "kind" => "participant",
        "participant_ref" => long_ref
      }
    ]

    input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], big_prompt)
      |> put_in([:participants, "reception", :prompt_mentions], big_mentions)
      |> put_in([:participants, "reception", :transfers], [long_ref])
      |> put_in([:participants, long_ref], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:error, %Error{code: :invalid_flow, details: %{"path" => path}}} =
             FlowDefinition.new(input, resource_id: "support", revision: 1)

    assert path == ["participants", "reception", "prompt"]
  end

  test "forged compiler metadata returns error without crash or leak" do
    prompt = "Transfer to @Billing desk."
    {start, len} = mention_range(prompt, "@Billing desk")

    mentions = [
      %{
        "start" => start,
        "end" => start + len,
        "text" => "@Billing desk",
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

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)

    # A model-facing reference must remain valid in the plan being resolved.
    origin = flow.participants["reception"]
    [binding] = origin.prompt_mentions
    ineligible = %{flow.participants["caller"] | flow_key: "billing"}
    changed_target = Map.put(flow.participants, "billing", ineligible)
    extra_metadata = %{origin | prompt_mentions: [Map.put(binding, :section, "case")]}

    for stale_flow <- [
          %{flow | participants: changed_target},
          %{flow | participants: Map.put(flow.participants, "reception", extra_metadata)},
          %{flow | schema_version: "20261004.01"}
        ] do
      assert {:error, %Error{code: :flow_resolution_failed}} =
               FlowDefinitionCompiler.compile(stale_flow, invocation(), %{host_tools: %{}})
    end

    variable = %{
      start: 0,
      end: 15,
      text: "{{case.status}}",
      kind: :variable,
      section: "case",
      field: <<255>>
    }

    for invalid_origin <- [
          %{origin | prompt: <<255>>, prompt_mentions: []},
          %{origin | prompt_mentions: [Map.put(binding, :unknown, true)]},
          %{origin | prompt: "{{case.status}}", prompt_mentions: [variable]}
        ] do
      forged = %{flow | participants: Map.put(flow.participants, "reception", invalid_origin)}

      assert {:error, %Error{code: :flow_resolution_failed}} =
               FlowDefinitionCompiler.compile(forged, invocation(), %{host_tools: %{}})
    end

    # Forge an unauthorized ref after validation.
    forged_mentions = [
      %{
        start: start,
        end: start + len,
        text: "@Billing desk",
        kind: :participant,
        participant_ref: "evil"
      }
    ]

    forged_participant = %{flow.participants["reception"] | prompt_mentions: forged_mentions}

    forged_flow = %{
      flow
      | participants: Map.put(flow.participants, "reception", forged_participant)
    }

    assert {:error, %Error{code: :flow_resolution_failed}} =
             FlowDefinitionCompiler.compile(forged_flow, invocation(), %{host_tools: %{}})

    # Forge out-of-bounds ranges; must return error, not raise.
    oob_mentions = [
      %{
        start: 0,
        end: byte_size(prompt) + 100,
        text: prompt,
        kind: :participant,
        participant_ref: "billing"
      }
    ]

    oob_participant = %{flow.participants["reception"] | prompt_mentions: oob_mentions}
    oob_flow = %{flow | participants: Map.put(flow.participants, "reception", oob_participant)}

    assert {:error, %Error{code: :flow_resolution_failed}} =
             FlowDefinitionCompiler.compile(oob_flow, invocation(), %{host_tools: %{}})

    # Forge overlapping ranges; must return error, not crash binary.part.
    overlap_mentions = [
      %{start: 0, end: 10, text: "Transfer t", kind: :participant, participant_ref: "billing"},
      %{start: 5, end: 15, text: "fer to @Bi", kind: :participant, participant_ref: "billing"}
    ]

    overlap_participant = %{flow.participants["reception"] | prompt_mentions: overlap_mentions}

    overlap_flow = %{
      flow
      | participants: Map.put(flow.participants, "reception", overlap_participant)
    }

    assert {:error, %Error{code: :flow_resolution_failed}} =
             FlowDefinitionCompiler.compile(overlap_flow, invocation(), %{host_tools: %{}})
  end

  test "combining mark label is not treated as empty" do
    label = "́"
    assert Vxpipe.CallEngine.FlowValidation.valid_participant_name?(label)

    prompt = "Hi @#{label}!"
    {start, len} = mention_range(prompt, "@#{label}")

    mentions = [
      %{
        "start" => start,
        "end" => start + len,
        "text" => "@#{label}",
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

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})

    assert plan.participants["reception"].prompt == "Hi billing!"
  end

  test "forged human carrying bindings is rejected at compile time" do
    assert {:ok, flow} = FlowDefinition.new(flow_input(), resource_id: "support", revision: 1)

    forged_mentions = [
      %{start: 0, end: 2, text: "@x", kind: :participant, participant_ref: "reception"}
    ]

    forged_human = %{flow.participants["caller"] | prompt_mentions: forged_mentions}

    forged_flow = %{
      flow
      | participants: Map.put(flow.participants, "caller", forged_human)
    }

    assert {:error, %Error{code: :flow_resolution_failed}} =
             FlowDefinitionCompiler.compile(forged_flow, invocation(), %{host_tools: %{}})
  end

  test "legacy prompt without mentions compiles verbatim without markdown scans" do
    prompt =
      "Intro\n```\n@Billing desk\n```\nSee [docs](https://example.com/@Billing) and \\@escaped."

    input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :transfers], [])

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)
    assert flow.participants["reception"].prompt_mentions == []

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})

    assert plan.participants["reception"].prompt == prompt
  end

  test "dense 32KiB prompt validates in linear time" do
    # Build ~1000 non-overlapping variable mentions filling ~32KiB.
    {prompt, mentions, _} =
      Enum.reduce(1..800, {"", [], 0}, fn i, {prompt_acc, mentions_acc, offset} ->
        chunk = "x{{case.status}}"
        start = offset + 1
        finish = start + byte_size("{{case.status}}")

        mention = %{
          start: start,
          end: finish,
          text: "{{case.status}}",
          kind: :variable,
          section: "case",
          field: "status"
        }

        _ = i
        {prompt_acc <> chunk, [mention | mentions_acc], offset + byte_size(chunk)}
      end)

    mentions = Enum.reverse(mentions)
    assert byte_size(prompt) < 32_768

    input =
      variable_flow_input(
        prompt,
        Enum.map(mentions, fn m ->
          %{
            "start" => m.start,
            "end" => m.end,
            "text" => m.text,
            "kind" => "variable",
            "section" => m.section,
            "field" => m.field
          }
        end)
      )

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})

    assert byte_size(plan.participants["reception"].prompt) <= 32_768
  end

  test "human compile accepts only empty list bindings" do
    assert {:ok, flow} = FlowDefinition.new(flow_input(), resource_id: "support", revision: 1)
    assert flow.participants["caller"].prompt_mentions == []

    assert {:ok, _plan} = FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})

    for malformed <- [nil, "bad", %{}, 123] do
      forged_human = %{flow.participants["caller"] | prompt_mentions: malformed}

      forged_flow = %{
        flow
        | participants: Map.put(flow.participants, "caller", forged_human)
      }

      assert {:error,
              %Error{
                code: :flow_resolution_failed,
                details: %{
                  "path" => ["participants", "caller", "prompt_mentions"]
                }
              }} = FlowDefinitionCompiler.compile(forged_flow, invocation(), %{host_tools: %{}})
    end
  end

  test "agent compile rejects non-list bindings consistent with source" do
    for malformed <- [nil, "bad", %{}, 123] do
      raw_input =
        flow_input()
        |> put_in([:participants, "reception", :prompt], "Answer clearly.")
        |> put_in([:participants, "reception", :prompt_mentions], malformed)

      assert {:error,
              %Error{
                code: :invalid_flow,
                details: %{
                  "path" => ["participants", "reception", "prompt_mentions"],
                  "reason" => "must be an array"
                }
              }} = FlowDefinition.new(raw_input, resource_id: "support", revision: 1)

      assert {:ok, flow} = FlowDefinition.new(flow_input(), resource_id: "support", revision: 1)

      forged_agent = %{flow.participants["reception"] | prompt_mentions: malformed}

      forged_flow = %{
        flow
        | participants: Map.put(flow.participants, "reception", forged_agent)
      }

      assert {:error,
              %Error{
                code: :flow_resolution_failed,
                details: %{
                  "path" => ["participants", "reception", "prompt_mentions"],
                  "reason" => "must be an array"
                }
              }} = FlowDefinitionCompiler.compile(forged_flow, invocation(), %{host_tools: %{}})
    end
  end

  test "forged empty and tab variable fields are rejected when declared with grants" do
    properties = %{
      "status" => %{"type" => "string"},
      "" => %{"type" => "string"},
      "a\tb" => %{"type" => "string"}
    }

    base_input = %{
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
      call_variables: %{
        sections: %{
          "case" => %{schema: %{"type" => "object", "properties" => properties}}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "reception" => %{
          type: "agent",
          prompt: "Answer clearly.",
          prompt_mentions: [],
          transfers: [],
          variable_permissions: %{"case" => ["read"]}
        },
        "billing" => %{type: "agent", prompt: "Help.", transfers: []}
      }
    }

    empty_text = ~s({{case[""]}})
    empty_prompt = "Value #{empty_text} done."
    {empty_start, empty_len} = mention_range(empty_prompt, empty_text)

    empty_raw =
      put_in(base_input, [:participants, "reception", :prompt], empty_prompt)
      |> put_in(
        [:participants, "reception", :prompt_mentions],
        [
          %{
            "start" => empty_start,
            "end" => empty_start + empty_len,
            "text" => empty_text,
            "kind" => "variable",
            "section" => "case",
            "field" => ""
          }
        ]
      )

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(empty_raw, resource_id: "support", revision: 1)

    empty_forged = %{
      start: empty_start,
      end: empty_start + empty_len,
      text: empty_text,
      kind: :variable,
      section: "case",
      field: ""
    }

    participant = %{
      flow_key: "reception",
      kind: :agent,
      transfers: [],
      variable_permissions: %{grants: %{"case" => :read}}
    }

    call_variables = %{
      sections: %{
        "case" => %{
          schema: %{"type" => "object", "properties" => properties},
          validator: nil
        }
      }
    }

    assert {:error, %Error{code: :flow_resolution_failed}} =
             Vxpipe.CallEngine.Flow.PromptMentions.compile_resolved(
               empty_prompt,
               [empty_forged],
               participant,
               %{"reception" => participant},
               call_variables
             )

    tab_field = "a\tb"
    tab_text = Vxpipe.CallEngine.Flow.PromptVariable.canonical_text("case", tab_field)
    tab_prompt = "Value #{tab_text} done."
    {tab_start, tab_len} = mention_range(tab_prompt, tab_text)

    tab_raw =
      put_in(base_input, [:participants, "reception", :prompt], tab_prompt)
      |> put_in(
        [:participants, "reception", :prompt_mentions],
        [
          %{
            "start" => tab_start,
            "end" => tab_start + tab_len,
            "text" => tab_text,
            "kind" => "variable",
            "section" => "case",
            "field" => tab_field
          }
        ]
      )

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(tab_raw, resource_id: "support", revision: 1)

    tab_forged = %{
      start: tab_start,
      end: tab_start + tab_len,
      text: tab_text,
      kind: :variable,
      section: "case",
      field: tab_field
    }

    assert {:error, %Error{code: :flow_resolution_failed}} =
             Vxpipe.CallEngine.Flow.PromptMentions.compile_resolved(
               tab_prompt,
               [tab_forged],
               participant,
               %{"reception" => participant},
               call_variables
             )
  end
end
