defmodule Vxpipe.Calls.TypedPromptMentionsTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{CallInvocation, FlowDefinition, FlowDefinitionCompiler}
  alias Vxpipe.CallEngine.AgentRuntime.ToolDescriptors
  alias Vxpipe.CallEngine.Error
  alias Vxpipe.Calls.{SavedMCPCompilationCatalog, SavedMCPToolNames}

  test "prepare_registration preserves bound occurrences and maps old aliases" do
    id = "123e4567-e89b-12d3-a456-426614174000"
    tool = "Search"
    legacy = legacy_name(id, tool)

    names =
      SavedMCPToolNames.from_records([
        %{id: id, server_name: "todo", catalog: [%{"name" => tool}]}
      ])

    new_name = names[{id, tool}]
    assert new_name != legacy

    prompt = "Use @tool:#{legacy} now."
    {s, l} = :binary.match(prompt, "@tool:#{legacy}")

    flow = %{
      participants: %{
        "reception" => %{
          prompt: prompt,
          tools: %{legacy => %{name: legacy, type: :mcp, integration: id, tool: tool}},
          prompt_mentions: [
            %{
              start: s,
              end: s + l,
              text: "@tool:#{legacy}",
              kind: :tool,
              tool_ref: legacy,
              target: %{type: :mcp, integration: id, tool: tool}
            }
          ]
        }
      },
      tool_visibility: %{overrides: %{}}
    }

    {upgraded, sources} = SavedMCPToolNames.prepare_registration(flow, names)
    assert upgraded.participants["reception"].tools |> Map.keys() == [new_name]

    # Saved source bytes stay intact; the mapping carries the old alias.
    [mention] = upgraded.participants["reception"].prompt_mentions
    assert mention.tool_ref == legacy
    assert upgraded.participants["reception"].prompt == prompt
    assert %{"reception" => {_original, aliases}} = sources
    assert aliases[legacy] == new_name

    # Intentional custom alias is preserved with no mapping.
    custom_flow = %{
      participants: %{
        "reception" => %{
          prompt: "Use @tool:custom now.",
          tools: %{"custom" => %{name: "custom", type: :mcp, integration: id, tool: tool}},
          prompt_mentions: [
            %{
              start: 4,
              end: 4 + byte_size("@tool:custom"),
              text: "@tool:custom",
              kind: :tool,
              tool_ref: "custom",
              target: %{type: :mcp, integration: id, tool: tool}
            }
          ]
        }
      },
      tool_visibility: %{overrides: %{}}
    }

    {custom_upgraded, custom_sources} = SavedMCPToolNames.prepare_registration(custom_flow, names)
    assert custom_upgraded.participants["reception"].tools |> Map.keys() == ["custom"]
    assert custom_sources == %{}
  end

  test "two integrations offering Search resolve by saved identity" do
    id_a = "11111111-1111-1111-1111-111111111111"
    id_b = "22222222-2222-2222-2222-222222222222"
    tool = "Search"

    records = [
      %{id: id_a, server_name: "alpha", catalog: [%{"name" => tool}]},
      %{id: id_b, server_name: "beta", catalog: [%{"name" => tool}]}
    ]

    names = SavedMCPToolNames.from_records(records)
    alias_a = names[{id_a, tool}]
    alias_b = names[{id_b, tool}]
    assert alias_a != alias_b

    prompt = "Use @tool:finder and @tool:#{alias_b}."
    {s1, l1} = :binary.match(prompt, "@tool:finder")
    {s2, l2} = :binary.match(prompt, "@tool:#{alias_b}")

    mentions = [
      %{
        "start" => s1,
        "end" => s1 + l1,
        "text" => "@tool:finder",
        "kind" => "tool",
        "tool_ref" => "finder",
        "target" => %{"type" => "mcp", "integration" => id_a, "tool" => tool}
      },
      %{
        "start" => s2,
        "end" => s2 + l2,
        "text" => "@tool:#{alias_b}",
        "kind" => "tool",
        "tool_ref" => alias_b,
        "target" => %{"type" => "mcp", "integration" => id_b, "tool" => tool}
      }
    ]

    input = %{
      schema_version: "20261128.01",
      incoming_call: %{caller: "caller", handled_by: "reception"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{provider: "fixture", model: "default"},
          text_to_speech: %{provider: "morse", model: "morse"},
          speech_to_text: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "reception" => %{
          type: "agent",
          prompt: prompt,
          prompt_mentions: mentions,
          tools: %{
            "finder" => %{type: "mcp", integration: id_a, tool: tool},
            alias_b => %{type: "mcp", integration: id_b, tool: tool}
          },
          transfers: []
        }
      }
    }

    assert {:ok, flow} = FlowDefinition.new(input, resource_id: "support", revision: 1)

    {:ok, catalog} = compilation_catalog(records)
    registries = %{host_tools: %{}, mcp_integrations: catalog}
    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation(), registries)
    assert plan.participants["reception"].prompt == "Use finder and #{alias_b}."

    assert {:ok, descriptors} =
             ToolDescriptors.compile(plan.participants["reception"].tools, nil, self())

    assert Enum.sort(Enum.map(descriptors, & &1.name)) == Enum.sort(["finder", alias_b])

    stale =
      put_in(input, [:participants, "reception", :tools, "finder"], %{
        type: "mcp",
        integration: id_b,
        tool: tool
      })

    assert {:error, %Error{details: %{"path" => path}}} =
             FlowDefinition.new(stale, resource_id: "support", revision: 1)

    assert path == ["participants", "reception", "prompt_mentions", "0"]
  end

  test "call plan compiler carries alias rewrites into prompt resolution" do
    id = "33333333-3333-3333-3333-333333333333"
    tool = "Search"
    legacy = legacy_name(id, tool)

    records = [
      %{
        id: id,
        server_name: "todo-connection-with-a-long-descriptive-name",
        catalog: [%{"name" => tool}]
      }
    ]

    names = SavedMCPToolNames.from_records(records)
    new_alias = names[{id, tool}]

    prompt = "Use @tool:#{legacy} now."
    {s, l} = :binary.match(prompt, "@tool:#{legacy}")

    flow_input = %{
      schema_version: "20261128.01",
      incoming_call: %{caller: "caller", handled_by: "reception"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{provider: "fixture", model: "default"},
          text_to_speech: %{provider: "morse", model: "morse"},
          speech_to_text: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "reception" => %{
          type: "agent",
          prompt: prompt,
          prompt_mentions: [
            %{
              "start" => s,
              "end" => s + l,
              "text" => "@tool:#{legacy}",
              "kind" => "tool",
              "tool_ref" => legacy,
              "target" => %{"type" => "mcp", "integration" => id, "tool" => tool}
            }
          ],
          tools: %{legacy => %{type: "mcp", integration: id, tool: tool}},
          transfers: []
        }
      }
    }

    assert {:ok, flow} = FlowDefinition.new(flow_input, resource_id: "support", revision: 1)
    {upgraded, sources} = SavedMCPToolNames.prepare_registration(flow, names)
    assert upgraded.participants["reception"].tools |> Map.keys() == [new_alias]

    {:ok, catalog} = compilation_catalog(records)
    registries = %{host_tools: %{}, mcp_integrations: catalog}

    # Old alias still compiles through the preserved mapping to the new registration.
    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(upgraded, invocation(), registries,
               prompt_sources: sources
             )

    assert Map.has_key?(plan.participants["reception"].tools, new_alias)
    assert plan.participants["reception"].prompt == "Use #{new_alias} now."

    # An intermediate qualified token would exceed the limit. The compiled name fits exactly.
    assert byte_size(new_alias) > byte_size("@tool:" <> legacy)
    padding = String.duplicate("x", 32_768 - byte_size(plan.participants["reception"].prompt))

    for {suffix, expected} <- [{padding, :ok}, {padding <> "x", :error}] do
      padded = put_in(flow_input, [:participants, "reception", :prompt], prompt <> suffix)
      assert {:ok, parsed} = FlowDefinition.new(padded, resource_id: "support", revision: 1)
      {registered, sources} = SavedMCPToolNames.prepare_registration(parsed, names)

      result =
        FlowDefinitionCompiler.compile(registered, invocation(), registries,
          prompt_sources: sources
        )

      case expected do
        :ok ->
          assert {:ok, plan} = result
          assert byte_size(plan.participants["reception"].prompt) == 32_768

        :error ->
          assert {:error, %Error{details: %{"path" => ["participants", "reception", "prompt"]}}} =
                   result
      end
    end
  end

  defp legacy_name(id, tool) do
    digest =
      :crypto.hash(:sha256, [id, 0, tool]) |> Base.encode16(case: :lower) |> binary_part(0, 12)

    prefix = tool |> String.replace(~r/[^a-zA-Z0-9_]+/, "_") |> String.slice(0, 47)
    "mcp_" <> prefix <> "_" <> digest
  end

  defp compilation_catalog(records) do
    full =
      Enum.map(records, fn record ->
        catalog =
          Enum.map(record.catalog, fn
            %{"name" => name} ->
              %{
                "name" => name,
                "description" => "T.",
                "inputSchema" => %{"type" => "object", "properties" => %{}}
              }

            %{name: name} ->
              %{
                "name" => name,
                "description" => "T.",
                "inputSchema" => %{"type" => "object", "properties" => %{}}
              }
          end)

        record
        |> Map.put(:catalog, catalog)
        |> Map.put(:generation, Map.get(record, :generation, 1))
      end)

    SavedMCPCompilationCatalog.from_records("tenant-demo", full)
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
end
