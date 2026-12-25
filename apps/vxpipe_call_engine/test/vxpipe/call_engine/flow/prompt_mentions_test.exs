defmodule Vxpipe.CallEngine.Flow.PromptMentionsTest do
  use ExUnit.Case, async: true

  import Vxpipe.CallEngine.Test.PromptMentionFixtures
  alias Vxpipe.CallEngine.Error
  alias Vxpipe.CallEngine.FlowDefinition
  alias Vxpipe.CallEngine.FlowDefinitionCompiler

  test "rejects unsorted, overlapping, and out-of-bounds ranges" do
    base_prompt = "Transfer to @Billing desk and {{case.status}}."

    {p_start, p_len} = mention_range(base_prompt, "@Billing desk")
    {v_start, v_len} = mention_range(base_prompt, "{{case.status}}")

    participant = %{
      "start" => p_start,
      "end" => p_start + p_len,
      "text" => "@Billing desk",
      "kind" => "participant",
      "participant_ref" => "billing"
    }

    variable = %{
      "start" => v_start,
      "end" => v_start + v_len,
      "text" => "{{case.status}}",
      "kind" => "variable",
      "section" => "case",
      "field" => "status"
    }

    # unsorted
    unsorted = variable_flow_input(base_prompt, [variable, participant])

    assert {:error, %Error{code: :invalid_flow, details: %{"path" => path}}} =
             FlowDefinition.new(unsorted, resource_id: "support", revision: 1)

    assert path == ["participants", "reception", "prompt_mentions", "1"]

    # overlapping
    overlapping_variable = %{variable | "start" => p_start + 1, "end" => v_start + v_len}
    overlapping = variable_flow_input(base_prompt, [participant, overlapping_variable])

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(overlapping, resource_id: "support", revision: 1)

    # out of bounds
    oob = [%{participant | "end" => byte_size(base_prompt) + 10}]

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(variable_flow_input(base_prompt, oob),
               resource_id: "support",
               revision: 1
             )
  end

  test "rejects slice mismatch, split character boundary, and missing leading @ " do
    prompt = "héllo @Billing desk"
    {start, _} = mention_range(prompt, "@Billing desk")

    mismatch = [
      %{
        "start" => start,
        "end" => start + 13,
        "text" => "@Wrong name!",
        "kind" => "participant",
        "participant_ref" => "billing"
      }
    ]

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(
               flow_input()
               |> put_in([:participants, "reception", :prompt], prompt)
               |> put_in([:participants, "reception", :prompt_mentions], mismatch)
               |> put_in([:participants, "reception", :transfers], ["billing"]),
               resource_id: "support",
               revision: 1
             )

    # split multibyte character: "hé" -> h(1) + é(2 bytes); offset 2 splits é
    split_prompt = "héllo"

    split = [
      %{
        "start" => 2,
        "end" => 5,
        "text" => "x",
        "kind" => "participant",
        "participant_ref" => "billing"
      }
    ]

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(
               flow_input()
               |> put_in([:participants, "reception", :prompt], split_prompt)
               |> put_in([:participants, "reception", :prompt_mentions], split)
               |> put_in([:participants, "reception", :transfers], ["billing"]),
               resource_id: "support",
               revision: 1
             )

    # missing leading @
    no_at_prompt = "Transfer to Billing desk."
    {ns, nl} = mention_range(no_at_prompt, "Billing desk")

    no_at = [
      %{
        "start" => ns,
        "end" => ns + nl,
        "text" => "Billing desk",
        "kind" => "participant",
        "participant_ref" => "billing"
      }
    ]

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(
               flow_input()
               |> put_in([:participants, "reception", :prompt], no_at_prompt)
               |> put_in([:participants, "reception", :prompt_mentions], no_at)
               |> put_in([:participants, "reception", :transfers], ["billing"]),
               resource_id: "support",
               revision: 1
             )
  end

  test "rejects dangling participant ref and never grants transfer by mention" do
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

    # billing exists but is not in reception transfers
    input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :prompt_mentions], mentions)
      |> put_in([:participants, "reception", :transfers], [])
      |> put_in([:participants, "billing"], %{
        type: "agent",
        prompt: "Help with billing.",
        transfers: []
      })

    assert {:error,
            %Error{
              code: :invalid_flow,
              details: %{"path" => ["participants", "reception", "prompt_mentions", "0"]}
            }} = FlowDefinition.new(input, resource_id: "support", revision: 1)
  end

  test "rejects unknown variable, missing grant, and text/section mismatch" do
    prompt = "Status {{case.unknown}}."
    {start, len} = mention_range(prompt, "{{case.unknown}}")

    base = fn text, section, field ->
      [
        %{
          "start" => start,
          "end" => start + len,
          "text" => text,
          "kind" => "variable",
          "section" => section,
          "field" => field
        }
      ]
    end

    # unknown field
    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(
               variable_flow_input(prompt, base.("{{case.unknown}}", "case", "unknown")),
               resource_id: "support",
               revision: 1
             )

    # text does not match section/field
    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(
               variable_flow_input(prompt, base.("{{case.unknown}}", "case", "status")),
               resource_id: "support",
               revision: 1
             )

    # unknown section
    prompt2 = "Status {{missing.status}}."
    {s2, l2} = mention_range(prompt2, "{{missing.status}}")

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(
               variable_flow_input(prompt2, [
                 %{
                   "start" => s2,
                   "end" => s2 + l2,
                   "text" => "{{missing.status}}",
                   "kind" => "variable",
                   "section" => "missing",
                   "field" => "status"
                 }
               ]),
               resource_id: "support",
               revision: 1
             )

    # revoked grant: reception has no grant for case
    no_grant_input =
      variable_flow_input("Status {{case.status}}.", [
        %{
          "start" => 7,
          "end" => 22,
          "text" => "{{case.status}}",
          "kind" => "variable",
          "section" => "case",
          "field" => "status"
        }
      ])
      |> put_in([:participants, "reception", :variable_permissions], %{})

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(no_grant_input, resource_id: "support", revision: 1)
  end

  test "rejects bindings in fenced code, inline code, escaped triggers, link urls, and email" do
    # fenced code
    fenced = "Intro\n```\n@Billing desk\n```\n"
    {fs, fl} = mention_range(fenced, "@Billing desk")

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(
               flow_input()
               |> put_in([:participants, "reception", :prompt], fenced)
               |> put_in([:participants, "reception", :prompt_mentions], [
                 %{
                   "start" => fs,
                   "end" => fs + fl,
                   "text" => "@Billing desk",
                   "kind" => "participant",
                   "participant_ref" => "billing"
                 }
               ])
               |> put_in([:participants, "reception", :transfers], ["billing"])
               |> put_in([:participants, "billing"], %{
                 type: "agent",
                 prompt: "Help.",
                 transfers: []
               }),
               resource_id: "support",
               revision: 1
             )

    # inline code
    inline = "Use `@Billing desk` here."
    {is, il} = mention_range(inline, "@Billing desk")

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(
               flow_input()
               |> put_in([:participants, "reception", :prompt], inline)
               |> put_in([:participants, "reception", :prompt_mentions], [
                 %{
                   "start" => is,
                   "end" => is + il,
                   "text" => "@Billing desk",
                   "kind" => "participant",
                   "participant_ref" => "billing"
                 }
               ])
               |> put_in([:participants, "reception", :transfers], ["billing"])
               |> put_in([:participants, "billing"], %{
                 type: "agent",
                 prompt: "Help.",
                 transfers: []
               }),
               resource_id: "support",
               revision: 1
             )

    # escaped
    escaped = "Transfer to \\@Billing desk."
    {es, el} = mention_range(escaped, "@Billing desk")

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(
               flow_input()
               |> put_in([:participants, "reception", :prompt], escaped)
               |> put_in([:participants, "reception", :prompt_mentions], [
                 %{
                   "start" => es,
                   "end" => es + el,
                   "text" => "@Billing desk",
                   "kind" => "participant",
                   "participant_ref" => "billing"
                 }
               ])
               |> put_in([:participants, "reception", :transfers], ["billing"])
               |> put_in([:participants, "billing"], %{
                 type: "agent",
                 prompt: "Help.",
                 transfers: []
               }),
               resource_id: "support",
               revision: 1
             )

    # link URL
    linked = "See [docs](https://example.com/@Billing) for info."
    {ls, ll} = mention_range(linked, "@Billing")

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(
               flow_input()
               |> put_in([:participants, "reception", :prompt], linked)
               |> put_in([:participants, "reception", :prompt_mentions], [
                 %{
                   "start" => ls,
                   "end" => ls + ll,
                   "text" => "@Billing",
                   "kind" => "participant",
                   "participant_ref" => "billing"
                 }
               ])
               |> put_in([:participants, "reception", :transfers], ["billing"])
               |> put_in([:participants, "billing"], %{
                 type: "agent",
                 prompt: "Help.",
                 transfers: []
               }),
               resource_id: "support",
               revision: 1
             )

    # email
    email = "Contact user@example.com for help."
    {ms, ml} = mention_range(email, "@example")

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(
               flow_input()
               |> put_in([:participants, "reception", :prompt], email)
               |> put_in([:participants, "reception", :prompt_mentions], [
                 %{
                   "start" => ms,
                   "end" => ms + ml,
                   "text" => "@example",
                   "kind" => "participant",
                   "participant_ref" => "billing"
                 }
               ])
               |> put_in([:participants, "reception", :transfers], ["billing"])
               |> put_in([:participants, "billing"], %{
                 type: "agent",
                 prompt: "Help.",
                 transfers: []
               }),
               resource_id: "support",
               revision: 1
             )
  end

  test "rejects malformed shapes, human mentions, and historical versions" do
    # not a list
    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(
               put_in(flow_input(), [:participants, "reception", :prompt_mentions], %{}),
               resource_id: "support",
               revision: 1
             )

    # bad kind
    prompt = "Hello @Billing desk."
    {s, l} = mention_range(prompt, "@Billing desk")

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(
               flow_input()
               |> put_in([:participants, "reception", :prompt], prompt)
               |> put_in([:participants, "reception", :prompt_mentions], [
                 %{
                   "start" => s,
                   "end" => s + l,
                   "text" => "@Billing desk",
                   "kind" => "unknown",
                   "participant_ref" => "billing"
                 }
               ])
               |> put_in([:participants, "reception", :transfers], ["billing"])
               |> put_in([:participants, "billing"], %{
                 type: "agent",
                 prompt: "Help.",
                 transfers: []
               }),
               resource_id: "support",
               revision: 1
             )

    # human must not carry mentions
    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(
               put_in(flow_input(), [:participants, "caller", :prompt_mentions], [
                 %{
                   "start" => 0,
                   "end" => 2,
                   "text" => "@x",
                   "kind" => "participant",
                   "participant_ref" => "reception"
                 }
               ]),
               resource_id: "support",
               revision: 1
             )

    # historical schema keeps old grammar
    historical =
      flow_input()
      |> Map.put(:schema_version, "20260915.01")
      |> Map.delete(:incoming_call)
      |> Map.put(:entry_caller, "caller")
      |> Map.put(:entry_receiver, "reception")
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :prompt_mentions], [
        %{
          "start" => s,
          "end" => s + l,
          "text" => "@Billing desk",
          "kind" => "participant",
          "participant_ref" => "billing"
        }
      ])
      |> put_in([:participants, "reception", :transfers], ["billing"])
      |> put_in([:participants, "billing"], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(historical, resource_id: "support", revision: 1)
  end

  test "empty quoted field returns error instead of crashing" do
    prompt = ~s(Value is {{case[""]}} done.)
    {start, len} = mention_range(prompt, ~s({{case[""]}}))

    mentions = [
      %{
        "start" => start,
        "end" => start + len,
        "text" => ~s({{case[""]}}),
        "kind" => "variable",
        "section" => "case",
        "field" => ""
      }
    ]

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(variable_flow_input(prompt, mentions),
               resource_id: "support",
               revision: 1
             )

    # Compiler lane must also return error, not crash.
    participant = %{
      flow_key: "reception",
      kind: :agent,
      transfers: [],
      variable_permissions: %{grants: %{"case" => :read}}
    }

    participants = %{"reception" => participant}

    call_variables = %{
      sections: %{"case" => %{schema: %{"type" => "object", "properties" => %{}}, validator: nil}}
    }

    assert {:error, %Error{code: :flow_resolution_failed}} =
             Vxpipe.CallEngine.Flow.PromptMentions.compile_resolved(
               prompt,
               [
                 %{
                   start: start,
                   end: start + len,
                   text: ~s({{case[""]}}),
                   kind: :variable,
                   section: "case",
                   field: ""
                 }
               ],
               participant,
               participants,
               call_variables
             )
  end

  test "single-quoted bracket form is rejected as non-canonical" do
    prompt = ~s(Value is {{case['status']}} done.)
    {start, len} = mention_range(prompt, ~s({{case['status']}}))

    mentions = [
      %{
        "start" => start,
        "end" => start + len,
        "text" => ~s({{case['status']}}),
        "kind" => "variable",
        "section" => "case",
        "field" => "status"
      }
    ]

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(variable_flow_input(prompt, mentions),
               resource_id: "support",
               revision: 1
             )
  end

  test "null and empty field attributes are rejected" do
    prompt = "Status {{case.status}}."
    {start, len} = mention_range(prompt, "{{case.status}}")

    for field <- [nil, ""] do
      mentions = [
        %{
          "start" => start,
          "end" => start + len,
          "text" => "{{case.status}}",
          "kind" => "variable",
          "section" => "case",
          "field" => field
        }
      ]

      assert {:error, %Error{code: :invalid_flow}} =
               FlowDefinition.new(variable_flow_input(prompt, mentions),
                 resource_id: "support",
                 revision: 1
               )
    end
  end

  test "null prompt_mentions is rejected in editable schemas" do
    input =
      flow_input()
      |> put_in([:participants, "reception", :prompt_mentions], nil)

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(input, resource_id: "support", revision: 1)
  end

  test "historical 20261004.01 schema rejects prompt_mentions field" do
    input =
      flow_input()
      |> Map.put(:schema_version, "20261004.01")
      |> put_in([:participants, "reception", :prompt_mentions], [])

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(input, resource_id: "support", revision: 1)
  end

  test "binding inside second inline code span is rejected" do
    prompt = "`first` and `@Desk`"
    {start, len} = mention_range(prompt, "@Desk")

    input =
      flow_input()
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :prompt_mentions], [
        %{
          "start" => start,
          "end" => start + len,
          "text" => "@Desk",
          "kind" => "participant",
          "participant_ref" => "billing"
        }
      ])
      |> put_in([:participants, "reception", :transfers], ["billing"])
      |> put_in([:participants, "billing"], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(input, resource_id: "support", revision: 1)
  end

  test "variable binding text must use exact canonical spelling" do
    for text <- ["{{ case . status }}", ~s({{case["status"]}})] do
      prompt = "Status #{text}."
      {start, len} = mention_range(prompt, text)

      mentions = [
        %{
          "start" => start,
          "end" => start + len,
          "text" => text,
          "kind" => "variable",
          "section" => "case",
          "field" => "status"
        }
      ]

      assert {:error, %Error{code: :invalid_flow}} =
               FlowDefinition.new(variable_flow_input(prompt, mentions),
                 resource_id: "support",
                 revision: 1
               ),
             "expected #{inspect(text)} to be rejected"
    end
  end

  test "long plain field uses bracket canonical form" do
    long = String.duplicate("a", 129)
    dot_text = "{{case.#{long}}}"
    dot_prompt = "Value #{dot_text}."
    {dot_start, dot_len} = mention_range(dot_prompt, dot_text)

    dot_mentions = [
      %{
        "start" => dot_start,
        "end" => dot_start + dot_len,
        "text" => dot_text,
        "kind" => "variable",
        "section" => "case",
        "field" => long
      }
    ]

    assert {:error, %Error{code: :invalid_flow}} =
             FlowDefinition.new(variable_flow_input(dot_prompt, dot_mentions, [long]),
               resource_id: "support",
               revision: 1
             )

    bracket_text = ~s({{case["#{long}"]}})
    bracket_prompt = "Value #{bracket_text}."
    {bracket_start, bracket_len} = mention_range(bracket_prompt, bracket_text)

    bracket_mentions = [
      %{
        "start" => bracket_start,
        "end" => bracket_start + bracket_len,
        "text" => bracket_text,
        "kind" => "variable",
        "section" => "case",
        "field" => long
      }
    ]

    input = variable_flow_input(bracket_prompt, bracket_mentions, [long])
    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(flow, invocation(), %{host_tools: %{}})

    assert plan.participants["reception"].prompt == "Value case[\"#{long}\"]."
  end
end
