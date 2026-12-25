defmodule Vxpipe.CallEngine.Flow.DataRequestTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.FlowDefinition

  @settings %{url: "https://example.com/crm", success_field: %{section: "crm", variable: "found"}}
  @tool %{type: "platform", tool: "data_request", settings: @settings}
  @owner %{
    type: "agent",
    prompt: "Check the account.",
    variable_permissions: %{"crm" => ["read"]},
    tools: %{"data_request" => @tool}
  }

  defp source do
    %{
      schema_version: FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "intake"},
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
        "intake" => @owner
      },
      call_variables: %{
        sections: %{
          "crm" => %{
            schema: %{
              "type" => "object",
              "properties" => %{"found" => %{"type" => ["boolean", "null"]}}
            }
          }
        }
      }
    }
  end

  defp parse(input), do: FlowDefinition.new(input, resource_id: "support", revision: 1)

  test "automatic retry is explicit and existing definitions stay agent-directed" do
    path = [:participants, "intake", :tools, "data_request", :settings, :retry_mode]
    assert {:ok, parsed} = parse(source())
    assert parsed.participants["intake"].tools["data_request"].settings.retry_mode == :agent

    for {value, mode} <- [{"agent", :agent}, {"automatic", :automatic}] do
      input = put_in(source(), path, value)
      assert {:ok, parsed} = parse(JSON.decode!(JSON.encode!(input)))
      assert parsed.participants["intake"].tools["data_request"].settings.retry_mode == mode
    end

    for invalid <- ["forever", false, nil, 1] do
      assert {:error, _} = parse(put_in(source(), path, invalid))
    end
  end

  test "protected aliases have one consistent action identity across agents" do
    tool = %{
      type: "mcp",
      integration: "records",
      tool: "lookup_customer",
      conversation_mode: "non_blocking"
    }

    input =
      source()
      |> put_in([:participants, "intake", :tools, "lookup"], tool)
      |> put_in([:participants, "intake", :tools, "data_request", :settings, :protected_tools], [
        "lookup"
      ])
      |> put_in([:participants, "billing"], %{@owner | tools: %{"lookup" => tool}})

    assert {:ok, _} = parse(input)
    {:ok, parsed} = parse(input)

    malformed = %Vxpipe.CallEngine.ResolvedCallPlan.ToolBinding{
      name: "lookup",
      type: :mcp,
      conversation_mode: :non_blocking
    }

    participants = put_in(parsed.participants["intake"].tools["lookup"], malformed).participants

    assert {:error, _} =
             Vxpipe.CallEngine.Flow.DataRequest.validate(
               participants,
               parsed.call_variables.sections
             )

    assert {:error, _} =
             parse(put_in(input, [:participants, "billing", :tools], %{"other" => tool}))

    assert {:error, _} =
             parse(
               put_in(input, [:participants, "billing", :tools, "lookup", :integration], "other")
             )
  end

  test "only an argument-free nonblocking binding owns its configured success field" do
    assert {:ok, flow} = parse(source())
    assert {:ok, ^flow} = parse(JSON.decode!(JSON.encode!(source())))
    tool = flow.participants["intake"].tools["data_request"]
    assert tool.conversation_mode == :non_blocking
    assert tool.settings.timeout_seconds == 120
    assert tool.settings.retry_limit == 1
    assert tool.settings.success_field == @settings.success_field
    refute inspect(tool) =~ @settings.url
  end

  test "validates the fixed name, URL, timing and tool-specific settings" do
    settings = Map.merge(@settings, %{retry_limit: 0, timeout_seconds: 7})

    assert {:ok, flow} =
             parse(
               put_in(
                 source(),
                 [:participants, "intake", :tools, "data_request", :settings],
                 settings
               )
             )

    assert flow.participants["intake"].tools["data_request"].settings.retry_limit == 0

    for invalid <- [
          %{url: nil},
          %{url: "http://example.com"},
          %{url: "https://user@example.com"},
          %{url: "https://example.com/#secret"},
          %{timeout_seconds: 0},
          %{timeout_seconds: 1_000_000_000_000},
          %{retry_limit: -1},
          %{retry_limit: 1.5},
          %{extra: true},
          %{success_field: %{section: "crm", variable: "missing"}}
        ] do
      assert {:error, %{code: :invalid_flow}} =
               parse(
                 put_in(
                   source(),
                   [:participants, "intake", :tools, "data_request", :settings],
                   Map.merge(@settings, invalid)
                 )
               )
    end

    for tools <- [
          %{"alias" => @tool},
          %{"data_request" => Map.delete(@tool, :settings)},
          %{"data_request" => Map.put(@tool, :conversation_mode, "blocking")},
          %{"hangup" => %{@tool | tool: "hangup"}}
        ] do
      assert {:error, %{code: :invalid_flow}} =
               parse(put_in(source(), [:participants, "intake", :tools], tools))
    end
  end

  test "rejects inaccessible, writable, ambiguous and non-boolean success fields" do
    for owner <- [
          @owner,
          %{type: "agent", prompt: "Help.", variable_permissions: %{"crm" => ["read", "write"]}}
        ] do
      assert {:error, %{code: :invalid_flow}} =
               parse(put_in(source(), [:participants, "other"], owner))
    end

    assert {:error, %{code: :invalid_flow}} =
             parse(put_in(source(), [:participants, "intake", :variable_permissions], %{}))

    for field <- [
          %{"type" => "boolean", "nullable" => false},
          %{"type" => "string"},
          %{"type" => "boolean", "enum" => [true]}
        ] do
      assert {:error, %{code: :invalid_flow}} =
               parse(
                 put_in(
                   source(),
                   [:call_variables, :sections, "crm", :schema, "properties", "found"],
                   field
                 )
               )
    end
  end

  test "agents can share a destination with distinct literal keys" do
    other =
      put_in(
        @owner,
        [:tools, "data_request", :settings, :success_field, :variable],
        "other.found"
      )

    input = put_in(source(), [:participants, "billing"], other)
    properties = [:call_variables, :sections, "crm", :schema, "properties"]
    flag = %{"type" => "boolean"}

    nested =
      put_in(input, properties ++ ["other"], %{
        "type" => "object",
        "properties" => %{"found" => flag}
      })

    assert {:error, %{code: :invalid_flow}} = parse(nested)
    assert {:ok, _} = parse(put_in(input, properties ++ ["other.found"], flag))
  end

  test "retains explicit export approval and validates protected action references" do
    path = [:participants, "intake", :tools, "data_request", :settings]

    policy =
      Map.merge(@settings, %{
        export_approved: true,
        evidence_sections: [],
        protected_tools: ["hangup"],
        protected_transfers: []
      })

    input =
      source()
      |> put_in(path, policy)
      |> put_in([:participants, "intake", :tools, "hangup"], %{type: "platform", tool: "hangup"})

    assert {:ok, flow} = parse(input)
    assert flow.participants["intake"].tools["data_request"].settings.export_approved

    for invalid <- [
          %{protected_tools: ["data_request"]},
          %{protected_tools: ["missing"]},
          %{protected_transfers: ["other"]},
          %{evidence_sections: ["missing"]},
          %{export_approved: "true"}
        ] do
      assert {:error, %{code: :invalid_flow}} =
               parse(put_in(input, path, Map.merge(policy, invalid)))
    end
  end
end
