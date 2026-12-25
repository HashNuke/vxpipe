defmodule Vxpipe.Console.FlowPromptAuthoringTest do
  use Vxpipe.Console.Test.PlatformEndpointCase, async: false

  import Phoenix.ConnTest, only: [json_response: 2]
  alias Vxpipe.Calls
  alias Vxpipe.Console.Test.MCPOAuth

  test "named mixed sources roundtrip across HTTP and MCP with exact compiled instructions",
       data do
    verify_roundtrip(data, named_mixed_source())
  end

  test "qualified participants and tools compile to the advertised text and speech names", data do
    source =
      Enum.reduce(["reception", "p5"], named_mixed_source(), fn key, flow ->
        update_in(flow, ["participants", key], &qualify_transfer_instruction/1)
      end)

    verify_roundtrip(data, source)
  end

  defp verify_roundtrip(data, source) do
    {:ok, full} = Calls.issue_api_key(data.tenant.key, "Mixed fixture", [:admin, :calls])
    base = "/api/tenants/#{data.tenant.key}/flows"

    created =
      rest_write(full.secret, :post, base, %{"flow_definition" => source}) |> json_response(201)

    assert created["flow"]["revision"] == 1
    assert created["flow"]["validation_errors"] == []
    id = created["flow"]["flow_id"]

    http_read = rest(full.secret, base <> "/" <> id) |> json_response(200)
    assert http_read["flow"]["flow_definition"] == source
    assert http_read["flow"]["latest_revision"] == 1
    assert http_read["flow"]["published_revision"] == nil

    oauth = MCPOAuth.equivalent_to_api_key(full.secret)
    session_id = session(oauth.access_token)

    mcp_read =
      tool(oauth.access_token, session_id, 2, "get_flow", %{
        tenant_key: data.tenant.key,
        flow_id: id
      })

    assert mcp_read["isError"] == false
    assert mcp_read["structuredContent"]["flow_definition"] == source
    assert mcp_read["structuredContent"]["revision"] == 1

    renamed = put_in(source, ["name"], "Second revision")

    updated =
      tool(oauth.access_token, session_id, 3, "update_flow", %{
        tenant_key: data.tenant.key,
        flow_id: id,
        flow_definition: renamed
      })

    assert updated["isError"] == false
    assert updated["structuredContent"]["revision"] == 2

    reread = rest(full.secret, base <> "/" <> id) |> json_response(200)
    assert reread["flow"]["flow_definition"] == renamed
    assert reread["flow"]["latest_revision"] == 2

    reread_mcp =
      tool(oauth.access_token, session_id, 4, "get_flow", %{
        tenant_key: data.tenant.key,
        flow_id: id,
        revision: 1
      })

    assert reread_mcp["structuredContent"]["flow_definition"] == source

    historical_source = reread_mcp["structuredContent"]["flow_definition"]
    call_variables = %{"case" => %{"status" => "open"}}
    incarnation_id = "mixed-test-#{id}"

    assert {:ok, flow} =
             Vxpipe.CallEngine.FlowDefinition.new(historical_source, resource_id: id, revision: 1)

    assert {:ok, invocation} =
             Vxpipe.CallEngine.CallInvocation.new(
               %{
                 flow: %{id: id, revision: 1},
                 initial_variables: call_variables,
                 transport: %{type: "web"}
               },
               tenant_id: data.tenant.key,
               actor_id: "mixed-fixture"
             )

    assert {:ok, plan} =
             Vxpipe.CallEngine.FlowDefinitionCompiler.compile(flow, invocation, %{host_tools: %{}})

    assert plan.participants["reception"].prompt ==
             "## Escalation\n\nIf **case.status** is disputed, transfer to p4."

    assert plan.participants["p5"].prompt ==
             "## Follow-up\n\nIf **case.status** needs review, transfer to p4."

    call_engine_settings =
      Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    agent_runtime =
      call_engine_settings
      |> Keyword.fetch!(:agent_runtime)
      |> Keyword.merge(
        fixture: {Vxpipe.CallEngine.TestAgentRuntimeModelProvider, [owner: self()]}
      )

    credential_source = {Vxpipe.CallEngine.TestTenantCredentialSource, {self(), %{}}}

    variables_server =
      start_supervised!(
        {Vxpipe.CallEngine.CallVariables,
         plan: plan, incarnation_id: incarnation_id, register: false},
        significant: false
      )

    activation_options = [
      owner: self(),
      agent_runtime: agent_runtime,
      credential_source: credential_source,
      call_variables: variables_server,
      incarnation_id: incarnation_id
    ]

    assert {:ok, text_activation} =
             Vxpipe.CallEngine.PlanStartup.AgentActivation.new(
               plan,
               plan.participants["reception"],
               activation_options
             )

    assert text_activation[:system_prompt] == plan.participants["reception"].prompt

    assert {:ok, text_descriptors} =
             Vxpipe.CallEngine.AgentRuntime.ToolDescriptors.compile(
               plan.participants["reception"].tools,
               Keyword.fetch!(text_activation, :variable_binding)
             )

    assert Enum.map(text_descriptors, & &1.name) |> Enum.sort() == [
             "read_variables",
             "transfer"
           ]

    descriptor = Enum.find(text_descriptors, &(&1.name == "transfer"))
    assert descriptor.input_schema["properties"]["destination"]["enum"] == ["p4", "p5"]

    assert descriptor.input_schema["properties"]["destination"]["description"] =~
             "Billing desk"

    assert descriptor.input_schema["properties"]["destination"]["description"] =~
             "Billing team"

    assert plan.participants["reception"].variable_permissions.grants == %{"case" => :read}

    text_binding = Keyword.fetch!(text_activation, :variable_binding)

    text_context = %Vxpipe.CallEngine.Tool.Context{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: incarnation_id,
      agent_participant_id: plan.participants["reception"].participant_id,
      source_participant_id: plan.participants["caller"].participant_id,
      connection_id: "mixed-connection",
      command_id: "mixed-command",
      correlation_id: "mixed-correlation"
    }

    assert {:ok, %{"sections" => %{"case" => %{"value" => %{"status" => "open"}}}}} =
             Vxpipe.CallEngine.CallVariables.Binding.execute(
               text_binding,
               "read_variables",
               %{"sections" => ["case"]},
               text_context
             )

    assert {:ok, shared} = Vxpipe.AgentRuntime.Prompt.load(:shared)

    expected_speech = shared.text <> "\n\n" <> plan.participants["p5"].prompt

    assert {:ok, activation, _registry} =
             Vxpipe.CallEngine.PlanStartup.SpeechToSpeechActivation.resolve(
               plan,
               plan.participants["p5"],
               call_variables: variables_server,
               incarnation_id: incarnation_id
             )

    assert activation.system_prompt == expected_speech

    assert Enum.map(activation.tools, & &1.name) |> Enum.sort() == [
             "read_variables",
             "transfer"
           ]

    speech_descriptor = Enum.find(activation.tools, &(&1.name == "transfer"))
    assert speech_descriptor.input_schema["properties"]["destination"]["enum"] == ["p4"]

    assert speech_descriptor.input_schema["properties"]["destination"]["description"] =~
             "Billing desk"

    assert plan.participants["p5"].variable_permissions.grants == %{"case" => :read}

    assert {:ok, speech_binding} =
             Vxpipe.CallEngine.PlanStartup.AgentActivation.variable_binding(
               plan,
               plan.participants["p5"],
               call_variables: variables_server,
               incarnation_id: incarnation_id
             )

    speech_context = %{
      text_context
      | agent_participant_id: plan.participants["p5"].participant_id
    }

    assert {:ok, %{"sections" => %{"case" => %{"value" => %{"status" => "open"}}}}} =
             Vxpipe.CallEngine.CallVariables.Binding.execute(
               speech_binding,
               "read_variables",
               %{"sections" => ["case"]},
               speech_context
             )

    publication =
      tool(oauth.access_token, session_id, 5, "publish_flow_revision", %{
        tenant_key: data.tenant.key,
        flow_id: id,
        revision: 1
      })

    assert publication["structuredContent"]["published_revision"] == 1

    creation_path = base <> "/" <> id <> "/calls"

    first_http =
      rest_write(full.secret, :post, creation_path, %{variables: call_variables}, [
        {"idempotency-key", "mixed-pinned-1"}
      ])

    assert %{"call" => %{"id" => call_id, "revision" => 1}} =
             json_response(first_http, 201)

    assert {:ok, stored} = Calls.fetch_call(data.tenant.key, call_id)
    assert stored.flow_revision == 1

    second_source = put_in(renamed, ["participants", "p4", "name"], "Accounts desk")

    second =
      rest_write(full.secret, :put, base <> "/" <> id, %{
        "flow_definition" => second_source,
        "base_revision" => 2
      })
      |> json_response(201)

    assert second["flow"]["revision"] == 3

    published_second =
      tool(oauth.access_token, session_id, 6, "publish_flow_revision", %{
        tenant_key: data.tenant.key,
        flow_id: id,
        revision: 3
      })

    assert published_second["structuredContent"]["published_revision"] == 3

    assert {:ok, reloaded} = Calls.fetch_call(data.tenant.key, call_id)
    assert reloaded.flow_revision == 1
    assert reloaded.initial_variables == call_variables
    assert reloaded.plan_digest == stored.plan_digest
    assert reloaded.plan.participants["reception"].prompt == plan.participants["reception"].prompt
    assert reloaded.plan.participants["p4"].name == "Billing desk"

    historical = rest(full.secret, base <> "/" <> id <> "?revision=1") |> json_response(200)
    assert historical["flow"]["flow_definition"] == source
    assert historical["flow"]["latest_revision"] == 3
    assert historical["flow"]["published_revision"] == 3

    second_call =
      tool(oauth.access_token, session_id, 7, "create_call", %{
        tenant_key: data.tenant.key,
        flow_id: id,
        variables: call_variables,
        idempotency_key: "mixed-pinned-2"
      })

    assert second_call["isError"] == false

    assert {:ok, fresh} =
             Calls.fetch_call(data.tenant.key, second_call["structuredContent"]["call_id"])

    assert fresh.flow_revision == 3
    assert fresh.plan.participants["p4"].name == "Accounts desk"

    assert fresh.plan.participants["reception"].prompt ==
             reloaded.plan.participants["reception"].prompt

    for call <- [reloaded, fresh] do
      artifact = participant_track(call.plan, "p4")
      assert artifact.kind == :participant_track
      assert artifact.participant_key == "p4"
      assert artifact.participant_id == call.plan.participants["p4"].participant_id
    end
  end

  test "duplicate malformed and protected stale updates are rejected on both transports", data do
    {:ok, full} = Calls.issue_api_key(data.tenant.key, "Boundary fixture", [:admin])
    source = named_mixed_source()
    base = "/api/tenants/#{data.tenant.key}/flows"

    created =
      rest_write(full.secret, :post, base, %{"flow_definition" => source}) |> json_response(201)

    id = created["flow"]["flow_id"]

    oauth = MCPOAuth.equivalent_to_api_key(full.secret)
    session_id = session(oauth.access_token)

    duplicate = put_in(source, ["participants", "p5", "name"], "Billing desk")

    http =
      rest_write(full.secret, :put, base <> "/" <> id, %{
        "flow_definition" => duplicate,
        "base_revision" => 1
      })
      |> json_response(422)

    assert http["error"]["code"] == "invalid_flow"
    assert http["error"]["path"] == ["participants", "p4", "name"]

    mcp =
      tool(oauth.access_token, session_id, 10, "update_flow", %{
        tenant_key: data.tenant.key,
        flow_id: id,
        flow_definition: duplicate,
        base_revision: 1
      })

    assert mcp["isError"] == true
    assert mcp["structuredContent"]["error"]["code"] == "invalid_flow"
    assert mcp["structuredContent"]["error"]["path"] == ["participants", "p4", "name"]
    assert mcp["structuredContent"]["error"] == http["error"]

    malformed = put_in(source, ["participants", "p4", "name"], " Billing desk")

    http =
      rest_write(full.secret, :put, base <> "/" <> id, %{
        "flow_definition" => malformed,
        "base_revision" => 1
      })
      |> json_response(422)

    assert http["error"]["code"] == "invalid_flow"
    assert http["error"]["path"] == ["participants", "p4", "name"]

    mcp =
      tool(oauth.access_token, session_id, 11, "update_flow", %{
        tenant_key: data.tenant.key,
        flow_id: id,
        flow_definition: malformed,
        base_revision: 1
      })

    assert mcp["isError"] == true
    assert mcp["structuredContent"]["error"]["code"] == "invalid_flow"
    assert mcp["structuredContent"]["error"]["path"] == ["participants", "p4", "name"]

    forged =
      update_in(source, ["participants", "reception"], fn agent ->
        agent
        |> qualify_transfer_instruction()
        |> update_in(["prompt_mentions"], fn mentions ->
          Enum.map(mentions, fn
            %{"kind" => "tool"} = mention ->
              %{mention | "target" => %{"type" => "platform", "tool" => "hangup"}}

            mention ->
              mention
          end)
        end)
      end)

    invalid =
      rest_write(full.secret, :put, base <> "/" <> id, %{
        "flow_definition" => forged,
        "base_revision" => 1
      })
      |> json_response(422)

    invalid_mcp =
      tool(oauth.access_token, session_id, 14, "update_flow", %{
        tenant_key: data.tenant.key,
        flow_id: id,
        flow_definition: forged,
        base_revision: 1
      })

    assert invalid["error"]["code"] == "invalid_flow"
    assert ["participants", "reception", "prompt_mentions", "1" | _] = invalid["error"]["path"]
    assert invalid_mcp["isError"]
    assert invalid_mcp["structuredContent"]["error"] == invalid["error"]

    with_p7 =
      put_in(source, ["participants", "p7"], %{
        "type" => "agent",
        "prompt" => "Help with overflow.",
        "transfers" => []
      })

    http =
      rest_write(full.secret, :put, base <> "/" <> id, %{"flow_definition" => with_p7})
      |> json_response(409)

    assert http["error"]["code"] == "revision_conflict"

    mcp =
      tool(oauth.access_token, session_id, 12, "update_flow", %{
        tenant_key: data.tenant.key,
        flow_id: id,
        flow_definition: with_p7
      })

    assert mcp["isError"] == true
    assert mcp["structuredContent"]["error"]["code"] == "revision_conflict"

    protected_ok =
      rest_write(full.secret, :put, base <> "/" <> id, %{
        "flow_definition" => with_p7,
        "base_revision" => 1
      })
      |> json_response(201)

    assert protected_ok["flow"]["revision"] == 2

    with_p8 =
      put_in(with_p7, ["participants", "p8"], %{
        "type" => "agent",
        "prompt" => "Help with escalation.",
        "transfers" => []
      })

    stale_http =
      rest_write(full.secret, :put, base <> "/" <> id, %{
        "flow_definition" => with_p8,
        "base_revision" => 1
      })
      |> json_response(409)

    assert stale_http["error"]["code"] == "revision_conflict"

    stale_mcp =
      tool(oauth.access_token, session_id, 13, "update_flow", %{
        tenant_key: data.tenant.key,
        flow_id: id,
        flow_definition: with_p8,
        base_revision: 1
      })

    assert stale_mcp["isError"] == true
    assert stale_mcp["structuredContent"]["error"]["code"] == "revision_conflict"

    latest = rest(full.secret, base <> "/" <> id) |> json_response(200)
    assert latest["flow"]["latest_revision"] == 2

    assert latest["flow"]["flow_definition"]["participants"]["p7"] ==
             with_p7["participants"]["p7"]

    refute Map.has_key?(latest["flow"]["flow_definition"]["participants"], "p8")
  end

  defp participant_track(plan, ref) do
    alias Vxpipe.CallEngine.{Recording.Stream, RoomRecording}
    alias Vxpipe.CallEngine.RoomIncarnationSupervisor.RecordingChildren

    {_, [{RoomRecording, options}]} =
      RecordingChildren.prepare(
        plan: plan,
        incarnation_id: "recording-test",
        room_mixer: [],
        recording: [enabled: true, targets: [{:individual_participants, [ref]}]]
      )

    [{:individual_tracks, [id]}] = Keyword.fetch!(options, :targets)
    mode = {:individual_track, id, "connection", "track"}

    identity =
      options |> Keyword.take([:tenant_id, :call_id, :room_id, :incarnation_id]) |> Map.new()

    configuration = %{
      identity: identity,
      participant_keys: Keyword.fetch!(options, :participant_keys)
    }

    track = RoomRecording.Streams.identity_with_reconnection(configuration, mode, 0)
    {:ok, stream} = Stream.new(track, mode, %{sample_rate: 8000, channels: 1})
    Vxpipe.Artifacts.RecordingLocator.specification(stream)
  end

  defp qualify_transfer_instruction(agent) do
    prompt =
      String.replace(
        agent["prompt"],
        "transfer to @Billing desk",
        "@tool:transfer to @participant:p4"
      )

    [variable, participant] = agent["prompt_mentions"]

    {tool_start, tool_length} = :binary.match(prompt, "@tool:transfer")
    {participant_start, participant_length} = :binary.match(prompt, "@participant:p4")

    tool = %{
      "kind" => "tool",
      "tool_ref" => "transfer",
      "target" => %{"type" => "participant_transfer"},
      "text" => "@tool:transfer",
      "start" => tool_start,
      "end" => tool_start + tool_length
    }

    participant =
      Map.merge(participant, %{
        "syntax" => "qualified",
        "text" => "@participant:p4",
        "start" => participant_start,
        "end" => participant_start + participant_length
      })

    %{agent | "prompt" => prompt, "prompt_mentions" => [variable, tool, participant]}
  end

  defp named_mixed_source do
    reception_prompt =
      "## Escalation\n\nIf **{{case.status}}** is disputed, transfer to @Billing desk."

    {v_start, v_len} = :binary.match(reception_prompt, "{{case.status}}")
    {p_start, p_len} = :binary.match(reception_prompt, "@Billing desk")

    speech_prompt =
      "## Follow-up\n\nIf **{{case.status}}** needs review, transfer to @Billing desk."

    {sv_start, sv_len} = :binary.match(speech_prompt, "{{case.status}}")
    {sp_start, sp_len} = :binary.match(speech_prompt, "@Billing desk")

    %{
      "schema_version" => "20261128.01",
      "name" => "Mixed names",
      "incoming_call" => %{"caller" => "caller", "handled_by" => "reception"},
      "defaults" => %{
        "model_type" => "llm",
        "capabilities" => %{
          "model_inference" => %{"provider" => "fixture", "model" => "test"},
          "speech_to_text" => %{"provider" => "morse", "model" => "morse"},
          "text_to_speech" => %{"provider" => "morse", "model" => "morse"}
        }
      },
      "call_variables" => %{
        "sections" => %{
          "case" => %{
            "schema" => %{
              "type" => "object",
              "properties" => %{"status" => %{"type" => "string"}}
            }
          }
        }
      },
      "participants" => %{
        "caller" => %{
          "type" => "human",
          "connection" => %{"service" => "web", "mode" => "receive", "admission" => "start_call"}
        },
        "reception" => %{
          "type" => "agent",
          "name" => "Reception desk",
          "prompt" => reception_prompt,
          "prompt_mentions" => [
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
              "participant_ref" => "p4"
            }
          ],
          "transfers" => ["p4", "p5"],
          "variable_permissions" => %{"case" => ["read"]}
        },
        "p4" => %{
          "type" => "agent",
          "name" => "Billing desk",
          "prompt" => "Help with billing.",
          "transfers" => []
        },
        "p5" => %{
          "type" => "agent",
          "name" => "Billing team",
          "model_type" => "speech_to_speech",
          "capabilities" => %{
            "speech_to_speech" => %{"provider" => "morse", "model" => "morse"}
          },
          "prompt" => speech_prompt,
          "prompt_mentions" => [
            %{
              "start" => sv_start,
              "end" => sv_start + sv_len,
              "text" => "{{case.status}}",
              "kind" => "variable",
              "section" => "case",
              "field" => "status"
            },
            %{
              "start" => sp_start,
              "end" => sp_start + sp_len,
              "text" => "@Billing desk",
              "kind" => "participant",
              "participant_ref" => "p4"
            }
          ],
          "transfers" => ["p4"],
          "variable_permissions" => %{"case" => ["read"]}
        }
      }
    }
  end
end
