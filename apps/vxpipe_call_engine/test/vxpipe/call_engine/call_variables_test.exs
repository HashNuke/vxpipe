defmodule Vxpipe.CallEngine.CallVariablesTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.Flow
  alias Vxpipe.CallEngine.CallInvocation
  alias Vxpipe.CallEngine.CallVariables
  alias Vxpipe.CallEngine.Archive.Handoff
  alias Vxpipe.CallEngine.Archive.Supervisor, as: ArchiveSupervisor
  alias Vxpipe.CallEngine.CallVariables.{BaselineSnapshot, UpdateSnapshot}
  alias Vxpipe.CallEngine.Command.{ReadCallVariables, UpdateCallVariables}
  alias Vxpipe.CallEngine.FlowCompiler
  alias Vxpipe.CallEngine.Error
  alias Vxpipe.CallEngine.TestArchiveWriter

  @schema_version Flow.schema_version()
  test "concurrent invocations register only one request and the duplicate cannot dispatch" do
    {server, context, _destination} = data_room()

    for invalid <- [Map.delete(context, :activation_id), %{context | activation_id: ""}, %{}] do
      assert {:error, :forbidden} = CallVariables.request_data(server, invalid)
    end

    results =
      1..8
      |> Task.async_stream(
        fn i ->
          CallVariables.request_data(server, %{context | tool_call_id: "tool-#{i}"})
        end,
        timeout: 5000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert [{:dispatch, request}] = Enum.filter(results, &match?({:dispatch, _}, &1))
    assert Enum.count(results, &(&1 == {:ok, :pending})) == 7
    assert request.caller_id == context.source_participant_id
    assert request.activation_id == context.activation_id
    assert request.incarnation_id == context.incarnation_id
    assert request.variables["customer"].value["id"] == "customer-1"
    refute Map.has_key?(request.variables, "private")
    refute inspect(request) =~ "customer-1"

    assert {:error, :forbidden} =
             CallVariables.request_data(server, %{context | incarnation_id: "different"})
  end

  defp data_room do
    input =
      flow_input()
      |> put_in([:call_variables, :sections, "customer", :schema, "properties", "found"], %{
        "type" => "boolean"
      })
      |> put_in([:participants, "reception", :tools], %{
        "data_request" => %{
          type: "platform",
          tool: "data_request",
          settings: %{
            url: "https://example.com/crm",
            export_approved: true,
            success_field: %{section: "customer", variable: "found"}
          }
        }
      })

    plan = resolved_plan(input)
    {:ok, flow} = Flow.new(input, resource_id: "support", revision: 1)
    settings = flow.participants["reception"].tools["data_request"].settings
    outputs = %{"customer" => ["found", "id"], "intake" => ["note", "priority"]}

    destination = %{
      id: "destination",
      tenant: plan.tenant_id,
      revision: 1,
      url: settings.url,
      fields: outputs
    }

    binding = %{
      flow: %{flow_id: "support", name: "Support", published_version: 3},
      settings: settings,
      destination: destination,
      outputs: outputs
    }

    plan = %{plan | data_requests: %{"reception" => binding}}
    owner = plan.participants["reception"]

    context = %{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: "rinc-test",
      agent_participant_id: owner.participant_id,
      activation_id: owner.activation_id,
      source_participant_id: plan.participants["caller"].participant_id,
      tool_call_id: "lookup"
    }

    server =
      start_supervised!(
        {CallVariables, [plan: plan, incarnation_id: "rinc-test", register: false]},
        significant: false
      )

    {server, context, destination}
  end

  test "readiness exposes initialized bindings without values or invalidation by ordinary updates" do
    %{server: server, identity: identity} = start_variables()
    assert {:ok, resource, :ready} = CallVariables.readiness(server)
    assert resource.kind == :call_variables
    assert resource.scope == :room
    refute inspect(resource) =~ "customer-1"
    refute inspect(resource) =~ "Exampleville"

    assert {:ok, command} =
             update_command(identity,
               section: "intake",
               expected_revision: 0,
               operation: {:merge, %{"note" => "new value"}}
             )

    assert {:ok, _result} = CallVariables.update(server, command)
    assert {:ok, ^resource, :ready} = CallVariables.readiness(server)
  end

  test "reads only requested authorized sections and fails a mixed forbidden read without values" do
    %{server: server, identity: identity} = start_variables()

    assert {:ok, command} =
             ReadCallVariables.new(
               identity ++
                 [sections: ["customer", "intake"], deadline: deadline()]
             )

    assert {:ok,
            %{
              "global_revision" => 0,
              "sections" => %{
                "customer" => %{
                  "revision" => 0,
                  "value" => %{
                    "id" => "customer-1",
                    "profile" => %{
                      "city" => "Exampleville",
                      "postal_code" => "12345"
                    }
                  }
                },
                "intake" => %{"revision" => 0, "value" => nil}
              }
            }} = CallVariables.read(server, command)

    assert {:ok, forbidden} =
             ReadCallVariables.new(
               identity ++
                 [sections: ["customer", "private"], deadline: deadline()]
             )

    assert {:error,
            %Error{
              code: :call_variables_forbidden,
              details: %{"section" => "private"}
            } = error} = CallVariables.read(server, forbidden)

    refute inspect(error) =~ "customer-1"
    refute inspect(error) =~ "Exampleville"
  end

  test "collection schemas expose only requested writable form fields even before collection" do
    %{plan: plan, server: server, identity: identity} = start_variables()

    assert {:ok, command} =
             ReadCallVariables.new(
               identity ++ [sections: ["customer", "intake"], deadline: deadline()]
             )

    expected = plan.call_variables.sections["intake"].schema
    assert {:ok, %{"collection_schemas" => schemas}} = CallVariables.read(server, command)
    assert schemas == %{"intake" => expected}
  end

  test "agent writes correct individual answers and errors expose only writable form schemas" do
    {binding, context} = variable_binding(start_variables(), "tool-answer")

    write = fn tool, args -> CallVariables.Binding.execute(binding, tool, args, context) end

    field = %{
      "section_name" => "intake",
      "variable_name" => "summary",
      "variable_value" => "first answer"
    }

    assert {:ok, %{"revision" => 1}} = write.("update_variable", field)
    merge = %{"section_name" => "intake", "data" => %{"priority" => 2}}
    assert {:ok, %{"revision" => 2}} = write.("update_variables", merge)

    assert {:ok, %{"revision" => 3, "value" => %{"summary" => "corrected", "priority" => 2}}} =
             write.("update_variable", %{field | "variable_value" => "corrected"})

    invalid = %{merge | "data" => %{"priority" => "high"}}

    assert {:ok, %{"error" => %{"details" => %{"expected_schema" => schema}}}} =
             write.("update_variables", invalid)

    assert {:ok, validator} = JSV.build(schema)
    assert {:error, _} = JSV.validate(invalid, validator)
    assert {:ok, _} = JSV.validate(merge, validator)

    for section <- ["private", "customer", "absent"] do
      assert {:ok, %{"error" => %{"code" => "call_variables_forbidden", "details" => details}}} =
               write.("update_variables", %{merge | "section_name" => section})

      assert details["expected_schema"] ==
               Vxpipe.CallEngine.Tool.UpdateVariables.definition().parameters
    end
  end

  test "variable writes reject missing or invalid tool call IDs without advancing the section" do
    {binding, context} = variable_binding(start_variables(), nil)

    for tool_call_id <- [nil, "", 42],
        {tool, args} <- [
          {"update_variable",
           %{section_name: "intake", variable_name: "priority", variable_value: 2}},
          {"update_variables", %{section_name: "intake", data: %{"priority" => 2}}}
        ] do
      assert {:error, :tool_failed} =
               CallVariables.Binding.execute(binding, tool, args, %{
                 context
                 | tool_call_id: tool_call_id
               })
    end

    assert {:ok, %{"sections" => %{"intake" => %{"revision" => 0}}}} =
             CallVariables.Binding.projection(binding)
  end

  test "a bound model variable write archives its 200-byte invocation ID" do
    handoff = open_archive()

    invocation_id = String.duplicate("x", 200)

    {binding, context} =
      variable_binding(start_variables(archive_handoff: handoff), invocation_id)

    assert_receive {:test_archive_write, baseline_writer, %BaselineSnapshot{}}
    send(baseline_writer, {:test_archive_write_result, :ok})

    args = %{section_name: "intake", data: %{"priority" => 2}}

    assert {:ok, %{"revision" => 1}} =
             CallVariables.Binding.execute(binding, "update_variables", args, context)

    assert_receive {:test_archive_write, writer, %UpdateSnapshot{section_revision: 1} = snapshot}

    assert %{source: :model, event_id: ^invocation_id} = snapshot

    send(writer, {:test_archive_write_result, :ok})
  end

  test "archives only changed leaf paths on each accepted write" do
    handoff = open_archive()
    %{server: server, identity: identity} = start_variables(archive_handoff: handoff)
    assert_receive {:test_archive_write, writer, %BaselineSnapshot{}}
    send(writer, {:test_archive_write_result, :ok})

    for {patch, expected} <- [
          {%{"address" => %{"city" => "One"}, "labels" => ["a"], "note" => nil},
           [["address", "city"], ["labels"], ["note"]]},
          {%{"address" => %{"city" => "One"}, "labels" => ["b"]}, [["labels"]]},
          {%{"labels" => ["b"]}, []}
        ] do
      {:ok, command} =
        update_command(identity,
          section: "intake",
          expected_revision: :current,
          operation: {:merge, patch}
        )

      assert {:ok, _} = CallVariables.update(server, command)
      assert_receive {:test_archive_write, writer, %UpdateSnapshot{} = snapshot}
      assert Map.get(snapshot, :changed_paths) == expected
      send(writer, {:test_archive_write_result, :ok})
    end
  end

  test "discovery reads all permitted sections when a form has more than 32 sections" do
    input = flow_input()
    names = for index <- 1..33, do: "intake_#{index}"
    sections = Map.new(names, &{&1, input.call_variables.sections["intake"]})
    grants = Map.new(names, &{&1, ["read", "write"]})
    input = update_in(input.call_variables.sections, &Map.merge(&1, sections))
    input = put_in(input.participants["reception"].variable_permissions, grants)
    plan = resolved_plan(input)
    agent = plan.participants["reception"]

    server =
      start_supervised!({CallVariables, plan: plan, incarnation_id: "rinc-test", register: false},
        significant: false
      )

    binding = CallVariables.Binding.new(server, plan, agent, "rinc-test")

    context = %Vxpipe.CallEngine.Tool.Context{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: "rinc-test",
      agent_participant_id: agent.participant_id,
      source_participant_id: "part-caller",
      connection_id: "connection",
      command_id: "cmd",
      correlation_id: "corr"
    }

    assert {:ok, %{"sections" => values, "collection_schemas" => schemas} = projection} =
             CallVariables.Binding.execute(binding, "read_variables", %{}, context)

    assert Enum.sort(Map.keys(values)) == Enum.sort(names)
    assert Enum.sort(Map.keys(schemas)) == Enum.sort(names)
    assert {:ok, ^projection} = CallVariables.Binding.projection(binding)

    assert {:ok, %{"error" => %{"code" => "invalid_command"}}} =
             CallVariables.Binding.execute(
               binding,
               "read_variables",
               %{"sections" => names},
               context
             )
  end

  test "authorizes the pinned tenant, room, incarnation, and participant identity" do
    %{server: server, identity: identity} = start_variables()

    for field <- [:tenant_id, :room_id, :incarnation_id, :participant_id] do
      assert {:ok, command} =
               ReadCallVariables.new(
                 identity
                 |> Keyword.put(field, "wrong")
                 |> Keyword.merge(sections: ["customer"], deadline: deadline())
               )

      assert {:error, %Error{code: :call_variables_forbidden, details: %{}}} =
               CallVariables.read(server, command)
    end
  end

  test "recursively merges objects, replaces arrays, clears nullable values, and advances revisions" do
    %{server: server, identity: identity} = start_variables()

    assert {:ok, first} =
             update_command(identity,
               section: "intake",
               expected_revision: 0,
               operation:
                 {:merge,
                  %{
                    "address" => %{
                      "city" => "First City",
                      "postal_code" => "12345"
                    },
                    "labels" => ["first"],
                    "note" => "temporary"
                  }}
             )

    assert {:ok,
            %{
              "section" => "intake",
              "revision" => 1,
              "global_revision" => 1,
              "value" => first_value
            }} = CallVariables.update(server, first)

    assert first_value["address"]["postal_code"] == "12345"

    assert {:ok, second} =
             update_command(identity,
               section: "intake",
               expected_revision: 1,
               operation:
                 {:merge,
                  %{
                    "address" => %{"city" => "Second City"},
                    "labels" => ["replacement"],
                    "note" => nil
                  }}
             )

    assert {:ok,
            %{
              "revision" => 2,
              "global_revision" => 2,
              "value" => %{
                "address" => %{
                  "city" => "Second City",
                  "postal_code" => "12345"
                },
                "labels" => ["replacement"],
                "note" => nil
              }
            }} = CallVariables.update(server, second)
  end

  test "updates a literal variable and rejects unknown, invalid, and stale updates atomically" do
    %{server: server, identity: identity} = start_variables()

    assert {:ok, direct} =
             update_command(identity,
               section: "intake",
               expected_revision: 0,
               operation: {:put, "summary", "Collected details"}
             )

    assert {:ok, %{"revision" => 1, "value" => %{"summary" => "Collected details"}}} =
             CallVariables.update(server, direct)

    invalid_operations = [
      {{:put, "summary.extra", "not a path"}, :invalid_call_variables_update},
      {{:put, "priority", "high"}, :invalid_call_variables_update},
      {{:merge, %{"priority" => 1, "unknown" => true}}, :invalid_call_variables_update}
    ]

    for {operation, code} <- invalid_operations do
      assert {:ok, command} =
               update_command(identity,
                 section: "intake",
                 expected_revision: 1,
                 operation: operation
               )

      assert {:error, %Error{code: ^code}} = CallVariables.update(server, command)
    end

    assert {:ok, stale} =
             update_command(identity,
               section: "intake",
               expected_revision: 0,
               operation: {:put, "priority", 1}
             )

    assert {:error,
            %Error{
              code: :call_variables_revision_conflict,
              details: %{"section" => "intake", "current_revision" => 1}
            }} = CallVariables.update(server, stale)

    assert {:ok, read} =
             ReadCallVariables.new(identity ++ [sections: ["intake"], deadline: deadline()])

    assert {:ok,
            %{
              "global_revision" => 1,
              "sections" => %{
                "intake" => %{
                  "revision" => 1,
                  "value" => %{"summary" => "Collected details"}
                }
              }
            }} = CallVariables.read(server, read)
  end

  test "rejects expired and oversized work without mutation" do
    %{server: server, identity: identity} = start_variables()

    assert {:ok, expired_read} =
             ReadCallVariables.new(
               identity ++
                 [sections: ["intake"], deadline: DateTime.add(DateTime.utc_now(), -1)]
             )

    assert {:error, %Error{code: :deadline_exceeded}} =
             CallVariables.read(server, expired_read)

    assert {:ok, oversized} =
             update_command(identity,
               section: "intake",
               expected_revision: 0,
               operation: {:put, "summary", String.duplicate("x", 20_000)}
             )

    assert {:error, %Error{code: :invalid_call_variables_update}} =
             CallVariables.update(server, oversized)

    assert {:ok, read} =
             ReadCallVariables.new(identity ++ [sections: ["intake"], deadline: deadline()])

    assert {:ok,
            %{
              "global_revision" => 0,
              "sections" => %{"intake" => %{"revision" => 0, "value" => nil}}
            }} = CallVariables.read(server, read)
  end

  test "hands an exact baseline and accepted update through the bounded private archive" do
    handoff = open_archive()
    %{server: server, identity: identity, plan: plan} = start_variables(archive_handoff: handoff)

    assert_receive {:test_archive_write, baseline_writer,
                    %BaselineSnapshot{
                      id: "vsnap_" <> _,
                      tenant_id: "tenant-demo",
                      call_id: call_id,
                      room_id: room_id,
                      incarnation_id: "rinc-test",
                      global_revision: 0,
                      sections: baseline_sections,
                      source_policy: %{"revision" => 0},
                      occurred_at: %DateTime{}
                    } = baseline}

    assert call_id == plan.call_id
    assert room_id == plan.room_id
    assert baseline_sections["customer"].value["id"] == "customer-1"
    assert baseline_sections["intake"].value == nil
    refute inspect(baseline) =~ "customer-1"
    send(baseline_writer, {:test_archive_write_result, :ok})

    assert {:ok, command} =
             update_command(identity,
               section: "intake",
               expected_revision: 0,
               operation: {:merge, %{"summary" => "Ready"}}
             )

    assert {:ok, %{"revision" => 1}} = CallVariables.update(server, command)

    assert_receive {:test_archive_write, update_writer,
                    %UpdateSnapshot{
                      id: "vsnap_" <> _,
                      command_id: command_id,
                      tenant_id: "tenant-demo",
                      call_id: ^call_id,
                      room_id: room_id,
                      incarnation_id: "rinc-test",
                      participant_id: participant_id,
                      activation_id: "act-test",
                      source_participant_id: "part-caller",
                      correlation_id: "corr-test",
                      source: :model,
                      event_id: "tool-call-test",
                      section: "intake",
                      section_revision: 1,
                      global_revision: 1,
                      sections: sections,
                      source_policy: %{"revision" => 0},
                      occurred_at: %DateTime{}
                    } = snapshot}

    assert command_id == command.id
    assert room_id == Keyword.fetch!(identity, :room_id)
    assert participant_id == Keyword.fetch!(identity, :participant_id)

    assert sections["customer"].value["id"] == "customer-1"
    assert sections["intake"].value == %{"summary" => "Ready"}
    assert sections["intake"].revision == 1
    refute inspect(snapshot) =~ "customer-1"
    refute inspect(:sys.get_state(server)) =~ "customer-1"
    send(update_writer, {:test_archive_write_result, :ok})
    assert eventually(fn -> Handoff.stats(handoff).pending == 0 end)
    assert %{accepted: 2, overflow: 0} = Handoff.stats(handoff)
  end

  test "keeps an accepted variable update local when the bounded archive is full" do
    handoff = open_archive(maximum_pending_facts: 1)
    %{server: server, identity: identity} = start_variables(archive_handoff: handoff)

    assert_receive {:test_archive_write, baseline_writer, %BaselineSnapshot{}}

    assert {:ok, command} =
             update_command(identity,
               section: "intake",
               expected_revision: 0,
               operation: {:put, "summary", "Accepted while storage is stalled"}
             )

    assert {:ok, %{"revision" => 1, "global_revision" => 1}} =
             CallVariables.update(server, command)

    assert %{accepted: 1, overflow: 1, pending: 1, incomplete?: true} =
             Handoff.stats(handoff)

    send(baseline_writer, {:test_archive_write_result, :ok})
    refute_receive {:test_archive_write, _writer, %UpdateSnapshot{}}, 50
  end

  test "serializes competing updates so only one matching revision succeeds" do
    %{server: server, identity: identity} = start_variables()

    commands =
      for priority <- [1, 2] do
        assert {:ok, command} =
                 update_command(identity,
                   section: "intake",
                   expected_revision: 0,
                   operation: {:put, "priority", priority},
                   event_id: "tool-call-#{priority}"
                 )

        command
      end

    results =
      commands
      |> Task.async_stream(&CallVariables.update(server, &1),
        ordered: false,
        timeout: :infinity,
        max_concurrency: 2
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.count(results, &match?({:ok, %{"revision" => 1}}, &1)) == 1

    assert Enum.count(
             results,
             &match?({:error, %Error{code: :call_variables_revision_conflict}}, &1)
           ) == 1
  end

  test "finishes an accepted queued update after its originating caller terminates" do
    handoff = open_archive()
    %{server: server, identity: identity} = start_variables(archive_handoff: handoff)

    assert_receive {:test_archive_write, baseline_writer, %BaselineSnapshot{}}
    send(baseline_writer, {:test_archive_write_result, :ok})
    assert eventually(fn -> Handoff.stats(handoff).pending == 0 end)

    assert {:ok, command} =
             update_command(identity,
               section: "intake",
               expected_revision: 0,
               operation: {:put, "summary", "Finish independently"}
             )

    :ok = :sys.suspend(server)
    task_supervisor = start_supervised!(Task.Supervisor)
    test_process = self()

    task =
      Task.Supervisor.async_nolink(task_supervisor, fn ->
        send(test_process, {:call_variables_update_ready, self()})

        receive do
          :begin_call_variables_update -> CallVariables.update(server, command)
        end
      end)

    assert_receive {:call_variables_update_ready, task_pid}
    assert :erlang.trace(task_pid, true, [:send]) == 1
    send(task_pid, :begin_call_variables_update)

    assert_receive {:trace, ^task_pid, :send,
                    {:"$gen_call", {_caller, _tag}, {:update, ^command}}, ^server},
                   5_000

    try do
      monitor = Process.monitor(task.pid)
      Process.exit(task.pid, :kill)
      assert_receive {:DOWN, ^monitor, :process, _pid, :killed}
    after
      :ok = :sys.resume(server)
    end

    assert_receive {:test_archive_write, update_writer,
                    %UpdateSnapshot{
                      section: "intake",
                      section_revision: 1,
                      sections: %{
                        "intake" => %{value: %{"summary" => "Finish independently"}}
                      }
                    }}

    send(update_writer, {:test_archive_write_result, :ok})
  end

  defp variable_binding(variables, tool_call_id) do
    %{server: server, plan: plan} = variables
    agent = plan.participants["reception"]
    binding = CallVariables.Binding.new(server, plan, agent, "rinc-test")

    context = %Vxpipe.CallEngine.Tool.Context{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: binding.incarnation_id,
      agent_participant_id: agent.participant_id,
      source_participant_id: "part-caller",
      connection_id: "connection",
      command_id: "cmd",
      agent_request_id: "request",
      tool_call_id: tool_call_id,
      correlation_id: "turn"
    }

    {binding, context}
  end

  defp start_variables(options \\ []) do
    plan = resolved_plan()
    incarnation_id = "rinc-test"

    child =
      {CallVariables, [plan: plan, incarnation_id: incarnation_id, register: false] ++ options}

    server = start_supervised!(child, significant: false)

    participant = plan.participants["reception"]

    %{
      server: server,
      plan: plan,
      identity: [
        tenant_id: plan.tenant_id,
        room_id: plan.room_id,
        incarnation_id: incarnation_id,
        participant_id: participant.participant_id
      ]
    }
  end

  defp open_archive(options \\ []) do
    options =
      Keyword.merge(
        [
          writer: {TestArchiveWriter, self()},
          maximum_pending_facts: 4,
          retry_delay_ms: 5,
          drain_timeout_ms: 1_000
        ],
        options
      )

    assert {:ok, handoff} = ArchiveSupervisor.open(options)

    on_exit(fn ->
      if Process.alive?(handoff.subscriber) do
        Handoff.source_stopped(handoff, :test_cleanup)
      end
    end)

    handoff
  end

  defp update_command(identity, options) do
    UpdateCallVariables.new(
      identity ++
        options ++
        [
          activation_id: "act-test",
          source_participant_id: "part-caller",
          correlation_id: "corr-test",
          source: :model,
          event_id: "tool-call-test",
          deadline: deadline()
        ]
    )
  end

  defp resolved_plan(input \\ flow_input()) do
    assert {:ok, flow} =
             Flow.new(input, resource_id: "support", revision: 1)

    invocation_input = %{
      flow: %{id: "support", revision: 1},
      initial_variables: %{
        "customer" => %{
          "id" => "customer-1",
          "profile" => %{
            "city" => "Exampleville",
            "postal_code" => "12345"
          }
        }
      },
      transport: %{type: "web"}
    }

    assert {:ok, invocation} =
             CallInvocation.new(invocation_input,
               tenant_id: "tenant-demo",
               actor_id: "actor-demo"
             )

    assert {:ok, plan} = FlowCompiler.compile(flow, invocation, registries())
    plan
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
      call_variables: %{
        sections: %{
          "customer" => %{
            schema: %{
              "type" => "object",
              "properties" => %{
                "id" => %{"type" => "string"},
                "profile" => %{
                  "type" => "object",
                  "properties" => %{
                    "city" => %{"type" => "string"},
                    "postal_code" => %{"type" => "string"}
                  },
                  "additionalProperties" => false
                }
              },
              "additionalProperties" => false
            }
          },
          "intake" => %{
            schema: %{
              "type" => "object",
              "properties" => %{
                "summary" => %{"type" => "string"},
                "priority" => %{"type" => "integer"},
                "address" => %{
                  "type" => "object",
                  "properties" => %{
                    "city" => %{"type" => "string"},
                    "postal_code" => %{"type" => "string"}
                  },
                  "additionalProperties" => false
                },
                "labels" => %{"type" => "array", "items" => %{"type" => "string"}},
                "note" => %{"type" => ["string", "null"]}
              },
              "additionalProperties" => false
            }
          },
          "private" => %{
            schema: %{
              "type" => "object",
              "properties" => %{"secret" => %{"type" => "string"}},
              "additionalProperties" => false
            }
          }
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
          variable_permissions: %{
            "customer" => ["read"],
            "intake" => ["read", "write"]
          }
        }
      }
    }
  end

  defp registries do
    %{
      host_tools: %{}
    }
  end

  defp deadline, do: DateTime.add(DateTime.utc_now(), 5, :second)

  defp eventually(predicate, attempts \\ 100)

  defp eventually(predicate, attempts) when attempts > 0 do
    if predicate.() do
      true
    else
      Process.sleep(5)
      eventually(predicate, attempts - 1)
    end
  end

  defp eventually(_predicate, 0), do: false
end
