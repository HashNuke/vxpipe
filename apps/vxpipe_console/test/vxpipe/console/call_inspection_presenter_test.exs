defmodule Vxpipe.Console.CallInspectionPresenterTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.Flow.{CapabilitySelection, ConnectionIntent}

  alias Vxpipe.CallEngine.ResolvedCallPlan

  alias Vxpipe.CallEngine.ResolvedCallPlan.{
    Capabilities,
    Participant,
    ToolBinding
  }

  alias Vxpipe.CallEngine.Usage.{Attribution, EffectiveAmount, ProviderContext}

  alias Vxpipe.Calls.{
    CallFact,
    CallHistory,
    CallSummary,
    PreparedCall,
    UsageReport,
    VariableSnapshot,
    VariableSnapshotHistory
  }

  alias Vxpipe.Console.{CallInspectionPresenter, CallInspectionResult}

  @tenant_key "tenantkey1234567"

  test "shows the opening press under Entry without adding it to the participant list" do
    prepared = prepared_call()

    entry = %{
      Map.fetch!(prepared.plan.participants, "assistant")
      | kind: :entry,
        participant_id: "entry-runtime",
        flow_key: "__entry__"
    }

    prepared = %{
      prepared
      | plan: %{
          prepared.plan
          | participants: Map.put(prepared.plan.participants, "__entry__", entry)
        }
    }

    press =
      fact(:keypad_pressed, 1, ~U[2026-09-16 09:00:00Z],
        participant_id: entry.participant_id,
        payload: %{
          "key" => "1",
          "event_id" => "opening",
          "pressed_by" => "caller",
          "outcome" => "ignored",
          "reason" => "opening_playing"
        }
      )

    history = CallHistory.new([press], %VariableSnapshotHistory{snapshots: [], latest: nil})

    response =
      CallInspectionPresenter.present(%{result() | history: history, prepared_call: prepared})

    refute Enum.any?(response["participants"], &(&1["id"] == entry.participant_id))

    assert [
             %{
               "value" => %{
                 "keypad" => %{
                   "owner_name" => "Entry",
                   "outcome" => %{"reason" => "opening_playing"}
                 }
               }
             }
           ] = response["timeline"]
  end

  test "presents the automatic Entry handoff" do
    trigger = %{"type" => "entry", "reason" => "opening_completed"}

    entry =
      fact(:participant_transfer_started, 1, ~U[2026-09-16 09:00:00Z],
        payload: %{"trigger" => trigger, "destination_participant_id" => "assistant-runtime"}
      )

    history = CallHistory.new([entry], %VariableSnapshotHistory{snapshots: [], latest: nil})

    response =
      CallInspectionPresenter.present(%{
        result()
        | history: history,
          prepared_call: prepared_call()
      })

    assert [transfer] = response["timeline"]
    assert transfer["value"]["trigger"] == trigger
  end

  test "presents the Entry key-wait handoff trigger" do
    trigger = %{"type" => "entry", "reason" => "key_wait_elapsed"}

    entry =
      fact(:participant_transfer_started, 1, ~U[2026-09-16 09:00:00Z],
        payload: %{"trigger" => trigger, "destination_participant_id" => "assistant-runtime"}
      )

    history = CallHistory.new([entry], %VariableSnapshotHistory{snapshots: [], latest: nil})

    response =
      CallInspectionPresenter.present(%{
        result()
        | history: history,
          prepared_call: prepared_call()
      })

    assert [transfer] = response["timeline"]
    assert transfer["value"]["trigger"] == trigger
  end

  test "projects a no-key-pressed terminal reason without inventing history" do
    inspection = result()

    response =
      CallInspectionPresenter.present(%{
        inspection
        | call: %{inspection.call | state: :ended, terminal_reason: :no_key_pressed}
      })

    assert response["call"]["terminal_reason"] == "no_key_pressed"
  end

  test "transfer failures display only recognized outcomes in the existing activity text" do
    for {trigger, cause, label} <- [
          {"model", "destination_connection_unavailable", "failed"},
          {"model", "staff_connection_failed", "failed"},
          {nil, "staff_connection_failed", "failed"},
          {"entry", "staff_busy", "busy"},
          {"entry", "staff_unanswered", "no answer"},
          {"entry", "staff_rejected", "declined"},
          {"entry", "destination_connection_unavailable", "failed"},
          {"entry", "staff_connection_failed", "connection failed"},
          {"entry", "private detail", "failed"}
        ] do
      failure =
        fact(:participant_transfer_failed, 1, ~U[2026-09-16 09:00:00Z],
          payload: %{
            "trigger" => if(trigger, do: %{"type" => trigger}),
            "cause" => cause,
            "destination_participant_id" => "assistant-runtime"
          }
        )

      history = CallHistory.new([failure], %VariableSnapshotHistory{snapshots: [], latest: nil})

      response =
        CallInspectionPresenter.present(%{
          result()
          | history: history,
            prepared_call: prepared_call()
        })

      assert [entry] = response["timeline"]
      assert entry["value"]["text"] == "Transfer to Assistant · #{label}"
    end
  end

  test "presents keypad actions and transfer triggers with the runtime participant identity" do
    trigger = %{"type" => "dtmf", "pressed_by" => "support", "event_id" => "press", "key" => "9"}

    facts = [
      fact(:keypad_pressed, 1, ~U[2026-09-16 09:00:00Z],
        payload:
          Map.merge(trigger, %{
            "outcome" => "applied",
            "action" => %{"type" => "transfer", "participant" => "assistant"}
          })
      ),
      fact(:participant_transfer_started, 2, ~U[2026-09-16 09:00:00Z],
        payload: %{"trigger" => trigger, "destination_participant_id" => "assistant-runtime"}
      )
    ]

    history = CallHistory.new(facts, %VariableSnapshotHistory{snapshots: [], latest: nil})
    prepared = prepared_call()
    people = Map.update!(prepared.plan.participants, "support", &%{&1 | name: "Front desk"})
    prepared = %{prepared | plan: %{prepared.plan | participants: people}}

    response =
      CallInspectionPresenter.present(%{result() | history: history, prepared_call: prepared})

    assert Enum.find(response["participants"], &(&1["id"] == "support-runtime"))["value"]["name"] ==
             "Front desk"

    assert [press, transfer] = response["timeline"]

    assert %{
             "pressed_by" => "support-runtime",
             "outcome" => %{"status" => "applied", "action" => "Transfer to Assistant"}
           } = press["value"]["keypad"]

    assert transfer["value"]["text"] == "Transfer to Assistant · started"
    assert transfer["value"]["trigger"] == %{trigger | "pressed_by" => "support-runtime"}
  end

  test "links declared variables to their scoped model card for running and ended calls" do
    inspection = result()
    snapshot = %{variable_snapshot() | changed_paths: [["status"]]}

    schema = %{
      "properties" => %{
        "status" => %{"type" => "string"},
        "extra" => %{"properties" => %{"code" => %{"type" => "string"}}}
      }
    }

    plan = %{
      inspection.prepared_call.plan
      | call_variables: %{sections: %{"order" => %{schema: schema}}}
    }

    history =
      CallHistory.new(history_facts(), %VariableSnapshotHistory{
        snapshots: [snapshot],
        latest: snapshot
      })

    for state <- [:running, :ended] do
      response =
        CallInspectionPresenter.present(%{
          inspection
          | history: history,
            prepared_call: %{inspection.prepared_call | plan: plan},
            call: %{inspection.call | state: state}
        })

      tool = Enum.find(response["timeline"], &(&1["kind"] == "tool-call"))

      assert response["variables"]["value"]["sections"]["order"]["properties"] == [
               %{"path" => ["extra", "code"], "last_setter" => nil},
               %{
                 "path" => ["status"],
                 "last_setter" => %{
                   "source" => "model",
                   "event_id" => "tool-1",
                   "conversation_item_id" => tool["id"]
                 }
               }
             ]
    end
  end

  test "running and ended inspections link a response to both sections and a later API edit to only its field" do
    inspection = result()
    id = "84c6848e-dab5-4807-92e2-d38fb3b41cdb"

    snapshot = %{
      variable_snapshot()
      | source: :data_request,
        request_id: id,
        event_id: "received",
        success: false,
        participant_id: nil,
        activation_id: nil,
        source_participant_id: nil,
        section: nil,
        section_revision: nil,
        changed_paths_by_section: %{"crm" => [["found"]], "order" => [["status"], ["id"]]},
        sections: %{
          "order" => %{
            revision: 2,
            value: %{"status" => "ready", "id" => "first", "extra" => "unchanged"}
          },
          "crm" => %{revision: 1, value: %{"found" => false}}
        }
    }

    updated = %{
      snapshot
      | id: "a-edited",
        source: :api,
        request_id: nil,
        event_id: "edit",
        success: nil,
        occurred_at: snapshot.occurred_at,
        global_revision: 5,
        changed_paths_by_section: %{"order" => [["id"]]},
        sections:
          put_in(snapshot.sections, ["order"], %{
            revision: 3,
            value: %{"id" => "second", "status" => "ready", "extra" => "unchanged"}
          })
    }

    declarations = %{
      sections: %{
        "order" => %{schema: %{"properties" => %{"id" => %{}, "status" => %{}, "extra" => %{}}}},
        "crm" => %{schema: %{"properties" => %{"found" => %{}}}}
      }
    }

    plan = %{inspection.prepared_call.plan | call_variables: declarations}

    history =
      CallHistory.new(history_facts(), %VariableSnapshotHistory{
        snapshots: [updated, snapshot],
        latest: updated
      })

    for state <- [:running, :ended] do
      response =
        CallInspectionPresenter.present(%{
          inspection
          | history: history,
            prepared_call: %{inspection.prepared_call | plan: plan},
            call: %{inspection.call | state: state}
        })

      updates =
        Enum.filter(
          response["timeline"],
          &(&1["value"]["event_kind"] == "call_variables_updated")
        )

      assert [
               %{
                 "id" => "variables-4",
                 "kind" => "activity",
                 "value" => %{
                   "text" => "Data request response",
                   "variable_update" => %{
                     "event_id" => "received",
                     "success" => false,
                     "request_id" => ^id,
                     "changes" => changes
                   }
                 }
               },
               %{
                 "id" => "a-edited",
                 "value" => %{"text" => "API update", "variable_update" => %{"source" => "api"}}
               }
             ] = updates

      assert %{"path" => ["id"], "value" => "first"} in changes["order"]
      refute JSON.encode!(updates) =~ "unchanged"
      refute JSON.encode!(updates) =~ "command-4"
      sections = response["variables"]["value"]["sections"]

      assert [%{"last_setter" => %{"conversation_item_id" => "variables-4"}}] =
               sections["crm"]["properties"]

      assert [
               %{"last_setter" => nil},
               %{"last_setter" => %{"conversation_item_id" => "a-edited"}},
               %{"last_setter" => %{"conversation_item_id" => "variables-4"}}
             ] = sections["order"]["properties"]

      assert response["variables"]["value"]["source"] == "api"
    end
  end

  test "clearing a previous decision has its own identity without reporting another callback" do
    inspection = result()

    item = %{
      variable_snapshot()
      | source: :data_request,
        success: nil,
        request_id: "84c6848e-dab5-4807-92e2-d38fb3b41cdb",
        changed_paths_by_section: %{"order" => [["status"]]},
        event_id: "cleared",
        sections: %{"order" => %{revision: 2, value: %{"status" => nil}}}
    }

    history = CallHistory.new([], %VariableSnapshotHistory{snapshots: [item], latest: item})

    plan = %{
      inspection.prepared_call.plan
      | call_variables: %{
          sections: %{"order" => %{schema: %{"properties" => %{"status" => %{}}}}}
        }
    }

    response =
      CallInspectionPresenter.present(%{
        inspection
        | history: history,
          prepared_call: %{inspection.prepared_call | plan: plan}
      })

    assert [
             %{
               "value" => %{
                 "text" => "Data request decision cleared",
                 "variable_update" => %{"decision_cleared" => true}
               }
             }
           ] = response["timeline"]
  end

  test "preserves canonical activity kinds for technical-event filtering" do
    inspection = result()

    kinds = [
      :usage_observed,
      :agent_output_delivery_progressed,
      :agent_output_delivered,
      :agent_output_delivery_started,
      :participant_transcription_final,
      :participant_turn_started,
      :agent_turn_completed,
      :agent_turn_failed
    ]

    facts =
      Enum.with_index(kinds, 1)
      |> Enum.map(fn {kind, sequence} ->
        fact(kind, sequence, ~U[2026-09-16 09:00:00Z], payload: %{})
      end)

    history = CallHistory.new(facts, %VariableSnapshotHistory{snapshots: [], latest: nil})
    response = CallInspectionPresenter.present(%{inspection | history: history})

    assert Enum.map(response["timeline"], & &1["value"]["event_kind"]) ==
             Enum.map(kinds, &Atom.to_string/1)
  end

  test "only an open response streams and delivery evidence drives speech independently" do
    inspection = result()
    started = %{inspection.call | state: :running, ended_at: nil, terminal_reason: nil}

    present = fn kinds, call ->
      facts =
        kinds
        |> Enum.with_index(1)
        |> Enum.map(fn {kind, seq} ->
          fact(kind, seq, ~U[2026-09-16 09:00:00Z],
            participant_id: "assistant-runtime",
            correlation_id: "turn",
            connection_id: "leg",
            payload: if(kind == :agent_output_generated, do: %{"text" => "Welcome"}, else: %{})
          )
        end)

      history = CallHistory.new(facts, %VariableSnapshotHistory{snapshots: [], latest: nil})
      json = CallInspectionPresenter.present(%{inspection | history: history, call: call})
      person = Enum.find(json["participants"], &(&1["id"] == "assistant-runtime"))
      message = Enum.find(Enum.reverse(json["timeline"]), &(&1["kind"] == "message"))
      {person["value"]["state"], message["value"]["state"]}
    end

    generated = [:participant_joined, :agent_output_generated]
    speaking = generated ++ [:agent_output_delivery_started]
    assert present.(generated, started) == {"listening", "streaming"}
    assert present.(speaking, started) == {"speaking", "streaming"}
    assert present.(speaking, inspection.call) == {"listening", "final"}

    assert present.(speaking ++ [:agent_output_generated, :agent_output_delivered], started) ==
             {"listening", "streaming"}

    assert present.(speaking ++ [:connection_detached], started) == {"listening", "final"}

    for kind <- [:agent_turn_completed, :agent_turn_failed, :agent_turn_interrupted] do
      assert present.(speaking ++ [kind], started) == {"listening", "final"}
    end
  end

  test "projects typed and legacy speech without exposing control JSON or invented attribution" do
    inspection = result()

    content = %{
      "type" => "participant_message",
      "participant_id" => "assistant-runtime",
      "message" => "okay",
      "agent_mode" => "listener"
    }

    payload = %{"content_format" => "structured_agent_message_v1", "content" => content}
    base_time = ~U[2026-09-16 09:00:00Z]

    facts = [
      fact(:agent_output_generated, 1, base_time,
        participant_id: "assistant-runtime",
        payload: payload
      ),
      fact(:agent_output_generated, 2, base_time,
        participant_id: "assistant-runtime",
        payload: %{payload | "content" => %{content | "message" => nil}}
      ),
      fact(:accepted_input, 3, base_time,
        participant_id: "caller-runtime",
        correlation_id: "human-turn-3",
        payload: %{"content" => "{\"message\":\"literal\"}"}
      ),
      fact(:agent_output_generated, 4, base_time,
        participant_id: "assistant-runtime",
        payload:
          payload |> Map.put("content_format", "future") |> Map.put("text", "must not fall back")
      ),
      fact(:agent_output_generated, 5, base_time,
        participant_id: "caller-runtime",
        payload: payload
      )
    ]

    history = CallHistory.new(facts, %VariableSnapshotHistory{snapshots: [], latest: nil})
    response = CallInspectionPresenter.present(%{inspection | history: history})

    messages =
      response["timeline"] |> Enum.filter(&(&1["kind"] == "message")) |> Enum.map(& &1["value"])

    assert Enum.map(messages, & &1["text"]) == ["okay", "{\"message\":\"literal\"}"]
    assert List.last(messages)["turn_id"] == "human-turn-3"
    refute Map.has_key?(hd(messages), "turn_id")
    assert hd(messages)["participant_id"] == "assistant-runtime"
    assert hd(messages)["agent_mode"] == "listener"
    assert hd(messages)["output_purpose"] == "backchannel"
    refute Map.has_key?(List.last(messages), "agent_mode")
    assert Enum.map(history.transcript, & &1.sequence) == [1, 3]
  end

  for {from, expected} <- [
        {nil, nil},
        {"+15550001001", %{"kind" => "phone", "phone_number" => "+15550001001"}},
        {"sip:caller@example.com", %{"kind" => "sip", "sip_uri" => "sip:caller@example.com"}}
      ] do
    @tag incoming_from: from
    @tag expected: expected
    test "shows the observed inbound caller #{inspect(from)} instead of the receiving number", %{
      incoming_from: from,
      expected: expected
    } do
      inspection = result()
      prepared = inspection.prepared_call
      plan = prepared.plan
      caller = Map.fetch!(plan.participants, plan.entry_caller)

      connection = %ConnectionIntent{
        service: "telnyx",
        mode: :receive,
        admission: :start_call,
        number: "+15550001002"
      }

      plan = %{
        plan
        | participants:
            Map.put(plan.participants, plan.entry_caller, %{caller | connection: connection})
      }

      prepared =
        prepared
        |> Map.put(:plan, plan)
        |> Map.put(:incoming_from, from)
        |> Map.put(:caller_id_number, if(from == "+15550001001", do: from))
        |> Map.put(:caller_sip_uri, if(from == "sip:caller@example.com", do: from))

      response = CallInspectionPresenter.present(%{inspection | prepared_call: prepared})
      [caller | _others] = response["participants"]
      assert caller["value"]["connection"] == expected
    end
  end

  test "shows both caller ID and SIP address without substituting a numeric display name" do
    inspection = result()
    prepared = inspection.prepared_call
    plan = prepared.plan
    caller = Map.fetch!(plan.participants, plan.entry_caller)

    connection = %ConnectionIntent{
      service: "telnyx",
      mode: :receive,
      admission: :start_call,
      number: "+15550001002"
    }

    plan = %{
      plan
      | participants:
          Map.put(plan.participants, plan.entry_caller, %{caller | connection: connection})
    }

    prepared =
      prepared
      |> Map.put(:plan, plan)
      |> Map.put(:incoming_from, "+15550001001")
      |> Map.put(:caller_id_number, "+15550001001")
      |> Map.put(:caller_sip_uri, "sip:caller@example.com")
      |> Map.put(:caller_id_name, "+15550001003")

    response = CallInspectionPresenter.present(%{inspection | prepared_call: prepared})
    [caller | _] = response["participants"]

    assert caller["value"]["connection"] == %{
             "kind" => "phone",
             "phone_number" => "+15550001001",
             "sip_uri" => "sip:caller@example.com",
             "caller_id_name" => "+15550001003"
           }
  end

  test "shows only normalized outgoing lifecycle metadata" do
    inspection = result()
    submitted = inspection.call.started_at
    answered = DateTime.add(submitted, 1, :second)
    ended = DateTime.add(submitted, 2, :second)

    call = %{
      inspection.call
      | outgoing_outcome: :answered,
        dial_submitted_at: submitted,
        answered_at: answered,
        dial_ended_at: ended
    }

    prepared = inspection.prepared_call
    prepared = %{prepared | plan: %{prepared.plan | direction: :outgoing}}

    response =
      CallInspectionPresenter.present(%{inspection | call: call, prepared_call: prepared})

    assert response["call"]["outgoing_outcome"] == "answered"
    assert response["call"]["dial_submitted_at"] == "2026-09-16T09:00:01.000Z"
    assert response["call"]["answered_at"] == "2026-09-16T09:00:02.000Z"
    assert response["call"]["dial_ended_at"] == "2026-09-16T09:00:03.000Z"
    refute Map.has_key?(response["call"], "initial_variables")
    refute Map.has_key?(response["call"], "idempotency_key")
  end

  test "converts complete database state into the versioned snapshot" do
    response = CallInspectionPresenter.present(result())

    assert response["schema_version"] == 1
    refute Map.has_key?(response, "older_cursor")
    refute Map.has_key?(response, "as_of")

    assert response["call"] == %{
             "id" => "call-public-id",
             "revision" => 4,
             "state" => "ended",
             "created_at" => "2026-09-16T09:00:00.000Z",
             "started_at" => "2026-09-16T09:00:01.000Z",
             "ended_at" => "2026-09-16T09:01:31.000Z",
             "terminal_reason" => "completed",
             "duration_ms" => 90_000,
             "recording" => "not_requested"
           }

    assert response["incarnation"] == %{
             "room_id" => "room-public-id",
             "incarnation_id" => "incarnation-public-id"
           }

    assert [caller, assistant, support] = response["participants"]
    assert caller["id"] == "caller-runtime"
    assert caller["revision"] == 6
    assert caller["value"]["role"] == "caller"
    assert caller["value"]["state"] == "left"
    assert caller["value"]["connection"] == %{"kind" => "webrtc"}

    assert caller["value"]["capabilities"] == [
             %{"name" => "STT", "provider" => "morse", "model" => "morse"}
           ]

    assert assistant["value"]["role"] == "agent"
    assert assistant["id"] == "assistant-runtime"
    assert assistant["revision"] == 0
    assert assistant["value"]["system_prompt"] == "Help the caller."

    assert assistant["value"]["capabilities"] == [
             %{
               "name" => "LLM",
               "provider" => "google",
               "model" => "gemini-2.5-flash"
             },
             %{"name" => "TTS", "provider" => "morse", "model" => "morse"}
           ]

    assert assistant["value"]["tools"] == [
             %{"name" => "lookup_order", "description" => ""}
           ]

    assert assistant["value"]["transfer_policies"] == [
             %{"name" => "support", "description" => ""}
           ]

    assert support["value"]["role"] == "human"
    assert support["value"]["capabilities"] == []
    refute Map.has_key?(response, "participant_configuration")

    assert Enum.map(response["timeline"], & &1["kind"]) == [
             "message",
             "activity",
             "tool-call",
             "message",
             "activity"
           ]

    [input, transcription, tool_call, output, left] = response["timeline"]
    assert input["value"]["text"] == "I need help"
    assert input["value"]["participant_id"] == "caller-runtime"
    assert transcription["value"]["text"] == "Participant transcription final"

    assert tool_call["value"]["tool_call_id"] == "tool-1"
    assert tool_call["id"] == tool_call["value"]["id"]
    assert tool_call["revision"] == 4
    assert tool_call["value"]["status"] == "completed"
    assert tool_call["value"]["request"] == %{}
    assert tool_call["value"]["response"] == %{"ok" => true}
    assert tool_call["value"]["response_status"] == 200

    assert output["value"]["text"] == "I found it"
    assert left["value"]["text"] == "Caller left"

    assert response["variables"] == %{
             "state" => "available",
             "value" => %{
               "revision" => 4,
               "source" => "model",
               "event_id" => "tool-1",
               "sections" => %{
                 "order" => %{
                   "revision" => 2,
                   "value" => %{"status" => "ready"}
                 }
               }
             }
           }

    assert [metric] = response["metrics"]
    assert String.starts_with?(metric["id"], "metric:")
    assert metric["revision"] == 0
    assert metric["value"]["value"] == 42
    assert metric["value"]["unit"] == "tokens"

    assert metric["value"]["scope"] == %{
             "kind" => "participant-capability",
             "participant_id" => "assistant-runtime",
             "capability" => "LLM"
           }

    assert response["completeness"]["state"] == "unconfirmed"

    encoded = JSON.encode!(response)
    refute encoded =~ @tenant_key
    refute encoded =~ "credential_name"
    refute encoded =~ "private-credential-selector"
    refute encoded =~ "source_policy"
  end

  test "presents capability selections archived before model became a top-level field" do
    inspection = result()
    prepared_call = inspection.prepared_call
    plan = prepared_call.plan
    caller = Map.fetch!(plan.participants, "caller")

    archived_selection = %{
      __struct__: CapabilitySelection,
      kind: :speech_to_text,
      provider: Vxpipe.Providers.Deepgram.Flux,
      profile: "deepgram-flux-stt",
      options: %{model: "flux-general-en"}
    }

    capabilities = %{caller.capabilities | speech_to_text: archived_selection}
    caller = %{caller | capabilities: capabilities}
    plan = %{plan | participants: Map.put(plan.participants, "caller", caller)}
    inspection = %{inspection | prepared_call: %{prepared_call | plan: plan}}

    [presented_caller | _rest] = CallInspectionPresenter.present(inspection)["participants"]

    assert presented_caller["value"]["capabilities"] == [
             %{
               "name" => "STT",
               "provider" => Vxpipe.Providers.Deepgram.Flux,
               "model" => "flux-general-en"
             }
           ]
  end

  test "does not fabricate ongoing duration or absent captured data" do
    call = %{call_summary() | state: :running, ended_at: nil, terminal_reason: nil}
    history = CallHistory.new([], %VariableSnapshotHistory{snapshots: [], latest: nil})

    response =
      CallInspectionPresenter.present(%CallInspectionResult{
        call: call,
        prepared_call: prepared_call(),
        history: history,
        usage: {:unavailable, :repository_unavailable}
      })

    assert response["call"]["duration_ms"] == nil
    assert length(response["participants"]) == 3
    refute Map.has_key?(response, "participant_configuration")
    assert response["variables"] == unavailable("not-captured")
    assert response["metrics"] == []
    assert response["metrics_availability"] == unavailable("not-loaded")
  end

  test "preserves captured empty tool arguments and an error response" do
    facts = [
      fact(:tool_call_started, 1, ~U[2026-09-16 09:00:01Z],
        tool_call_id: "tool-error",
        payload: %{"name" => "lookup", "arguments" => %{}}
      ),
      fact(:tool_call_failed, 2, ~U[2026-09-16 09:00:02Z],
        tool_call_id: "tool-error",
        payload: %{
          "name" => "lookup",
          "reason" => %{"message" => "upstream failed"},
          "response_status" => 503
        }
      )
    ]

    history = CallHistory.new(facts, %VariableSnapshotHistory{snapshots: [], latest: nil})

    response =
      CallInspectionPresenter.present(%CallInspectionResult{
        call: call_summary(),
        prepared_call: prepared_call(),
        history: history,
        usage: {:available, %UsageReport{amounts: [], totals: []}}
      })

    assert [tool_call] = response["timeline"]
    assert tool_call["value"]["status"] == "failed"
    assert tool_call["value"]["request"] == %{}
    assert tool_call["value"]["response"] == %{"message" => "upstream failed"}
    assert tool_call["value"]["response_status"] == 503
  end

  test "keeps usage amounts with distinct settlement provenance as distinct metrics" do
    report = usage_report()
    [provider_reported] = report.amounts

    locally_measured = %{
      provider_reported
      | provenance: :locally_measured,
        quantity: 41,
        observation_ids: ["usage-2"]
    }

    history =
      CallHistory.new(
        [
          fact(:usage_observed, 9, ~U[2026-09-16 09:00:09Z],
            id: "usage-2",
            payload: %{"attempt_id" => "model-attempt-1"}
          )
        ],
        %VariableSnapshotHistory{snapshots: [], latest: nil}
      )

    response =
      CallInspectionPresenter.present(%CallInspectionResult{
        call: call_summary(),
        prepared_call: prepared_call(),
        history: history,
        usage:
          {:available, %UsageReport{amounts: [provider_reported, locally_measured], totals: []}}
      })

    assert [first, second] = response["metrics"]
    refute first["id"] == second["id"]
    assert Enum.map([first, second], & &1["revision"]) |> Enum.sort() == [0, 9]
  end

  test "interleaved commands and agent activations reusing one provider call ID keep their own tools" do
    at = ~U[2026-09-16 09:00:01Z]

    tool = fn kind, sequence, agent, activation, command, payload ->
      base =
        fact(kind, sequence, at, tool_call_id: "reused", participant_id: agent, payload: payload)

      %{base | activation_id: activation, command_id: command}
    end

    start = fn name -> %{"name" => name, "arguments" => %{"account" => name}} end
    complete = fn name -> %{"name" => name, "result" => name} end

    facts = [
      tool.(:tool_call_started, 1, "agent", "one", "command-x", start.("first")),
      tool.(:tool_call_started, 2, "agent", "one", "command-y", start.("second")),
      tool.(:tool_call_started, 3, "other-agent", "two", "command-x", start.("third")),
      tool.(:tool_call_completed, 4, "other-agent", "two", "command-x", complete.("third")),
      tool.(:tool_call_completed, 5, "agent", "one", "command-y", complete.("second")),
      tool.(:tool_call_completed, 6, "agent", "one", "command-x", complete.("first"))
    ]

    project = fn rows ->
      history = CallHistory.new(rows, %VariableSnapshotHistory{snapshots: [], latest: nil})
      CallInspectionPresenter.present(%{result() | history: history})["timeline"]
    end

    initial = project.([hd(facts)])
    tools = Enum.map(project.(facts), & &1["value"])
    assert length(tools) == 3
    assert length(Enum.uniq_by(tools, & &1["id"])) == 3

    for t <- tools do
      assert t["tool_call_id"] == "reused"
      assert t["response"] == t["request"]["account"]
      assert t["name"] == t["response"]
    end

    first = Enum.find(tools, &(&1["name"] == "first"))
    assert first["id"] == hd(initial)["id"]

    assert Map.take(first, ~w(participant_id activation_id command_id)) ==
             %{"participant_id" => "agent", "activation_id" => "one", "command_id" => "command-x"}
  end

  test "uses source sequence rather than timestamp to reduce a tool-call lifecycle" do
    facts = [
      fact(:tool_call_started, 10, ~U[2026-09-16 09:00:10Z],
        tool_call_id: "tool-out-of-order",
        payload: %{"name" => "lookup"}
      ),
      fact(:tool_call_completed, 11, ~U[2026-09-16 09:00:09Z],
        tool_call_id: "tool-out-of-order",
        payload: %{"name" => "lookup", "result" => %{"ok" => true}}
      )
    ]

    response =
      CallInspectionPresenter.present(%CallInspectionResult{
        call: call_summary(),
        prepared_call: prepared_call(),
        history: CallHistory.new(facts, %VariableSnapshotHistory{snapshots: [], latest: nil}),
        usage: {:available, %UsageReport{amounts: [], totals: []}}
      })

    assert [tool_call] = response["timeline"]
    assert tool_call["revision"] == 11
    assert tool_call["value"]["status"] == "completed"
    assert tool_call["value"]["response"] == %{"ok" => true}
  end

  test "uses the selected cumulative correction fact as the metric revision" do
    [amount] = usage_report().amounts

    correction = %{
      amount
      | quantity: 43,
        status: :correction,
        observation_ids: ["usage-correction"]
    }

    history =
      CallHistory.new(
        [
          fact(:usage_observed, 12, ~U[2026-09-16 09:00:12Z],
            id: "usage-correction",
            payload: %{"attempt_id" => "model-attempt-1"}
          )
        ],
        %VariableSnapshotHistory{snapshots: [], latest: nil}
      )

    response =
      CallInspectionPresenter.present(%CallInspectionResult{
        call: call_summary(),
        prepared_call: prepared_call(),
        history: history,
        usage: {:available, %UsageReport{amounts: [correction], totals: []}}
      })

    assert [metric] = response["metrics"]
    assert metric["revision"] == 12
    assert metric["value"]["value"] == 43
  end

  test "presents agent speech-to-speech selections with distinct transcript provenance" do
    assessment = result()
    plan = assessment.prepared_call.plan
    assistant = plan.participants["assistant"]

    sts_caps = %Capabilities{
      speech_to_speech: selection(:speech_to_speech, "morse", "morse")
    }

    participants = Map.put(plan.participants, "assistant", %{assistant | capabilities: sts_caps})
    plan = %{plan | participants: participants}
    prepared_call = %{assessment.prepared_call | plan: plan}
    response = CallInspectionPresenter.present(%{assessment | prepared_call: prepared_call})

    assert [caller, presented_assistant, _support] = response["participants"]

    assert caller["value"]["capabilities"] == [
             %{"name" => "STT", "provider" => "morse", "model" => "morse"}
           ]

    assert presented_assistant["value"]["capabilities"] == [
             %{"name" => "STS", "provider" => "morse", "model" => "morse"}
           ]
  end

  test "quality excludes private data and exposes duration instead of machine timestamps" do
    stream = %{start_ms: -1234, end_ms: -34, expected: 60, address: "private"}
    response = result() |> Map.put(:audio_quality, [stream]) |> CallInspectionPresenter.present()
    assert response["audio_quality"] == [%{"expected" => 60, "duration_ms" => 1200}]
    refute Map.has_key?(CallInspectionPresenter.present(result()), "audio_quality")
  end

  defp result do
    snapshot = variable_snapshot()

    history =
      CallHistory.new(history_facts(), %VariableSnapshotHistory{
        snapshots: [snapshot],
        latest: snapshot
      })

    %CallInspectionResult{
      call: call_summary(),
      prepared_call: prepared_call(),
      history: history,
      usage: {:available, usage_report()}
    }
  end

  defp call_summary do
    %CallSummary{
      id: "call-public-id",
      tenant_key: @tenant_key,
      flow_id: "flow-public-id",
      flow_revision: 3,
      state: :ended,
      created_at: ~U[2026-09-16 09:00:00Z],
      started_at: ~U[2026-09-16 09:00:01Z],
      ended_at: ~U[2026-09-16 09:01:31Z],
      terminal_reason: :completed,
      latest_variable_revision: 4
    }
  end

  defp history_facts do
    [
      fact(:accepted_input, 1, ~U[2025-12-31 23:59:59Z],
        participant_id: "caller-runtime",
        payload: %{"content" => "I need help", "modality" => "text"}
      ),
      fact(:participant_transcription_final, 2, ~U[2026-01-01 00:00:00Z],
        participant_id: "caller-runtime",
        payload: %{"text" => "I need help", "final" => true}
      ),
      fact(:tool_call_started, 3, ~U[2026-01-01 00:00:01Z],
        participant_id: "assistant-runtime",
        tool_call_id: "tool-1",
        payload: %{"name" => "lookup_order", "arguments" => %{}}
      ),
      fact(:tool_call_completed, 4, ~U[2026-01-01 00:00:02Z],
        participant_id: "assistant-runtime",
        tool_call_id: "tool-1",
        payload: %{
          "name" => "lookup_order",
          "result" => %{"ok" => true},
          "response_status" => 200
        }
      ),
      fact(:agent_output_generated, 5, ~U[2026-01-01 00:00:03Z],
        participant_id: "assistant-runtime",
        payload: %{"text" => "I found it", "will_be_spoken" => true}
      ),
      fact(:participant_left, 6, ~U[2026-01-01 00:00:04Z],
        participant_id: "caller-runtime",
        payload: %{"reason" => "completed"}
      )
    ]
  end

  defp fact(kind, sequence, occurred_at, options) do
    {:ok, fact} =
      CallFact.new(
        id: Keyword.get(options, :id, "fact-#{sequence}"),
        kind: kind,
        sequence: sequence,
        tenant_key: @tenant_key,
        call_id: "call-public-id",
        room_id: "room-public-id",
        incarnation_id: "incarnation-public-id",
        participant_id: Keyword.get(options, :participant_id),
        connection_id: Keyword.get(options, :connection_id),
        tool_call_id: Keyword.get(options, :tool_call_id),
        correlation_id: Keyword.get(options, :correlation_id),
        occurred_at: occurred_at,
        source_policy: %{"revision" => 1, "credential_name" => "private-value"},
        payload: Keyword.fetch!(options, :payload)
      )

    fact
  end

  defp variable_snapshot do
    {:ok, snapshot} =
      VariableSnapshot.new(
        id: "variables-4",
        kind: :update,
        tenant_key: @tenant_key,
        call_id: "call-public-id",
        room_id: "room-public-id",
        incarnation_id: "incarnation-public-id",
        global_revision: 4,
        sections: %{"order" => %{revision: 2, value: %{"status" => "ready"}}},
        source_policy: %{"revision" => 1},
        command_id: "command-4",
        participant_id: "assistant-runtime",
        activation_id: "activation-4",
        source_participant_id: "caller",
        correlation_id: "turn-4",
        source: :model,
        event_id: "tool-1",
        section: "order",
        section_revision: 2,
        occurred_at: ~U[2026-01-01 00:00:03Z]
      )

    snapshot
  end

  defp prepared_call do
    %PreparedCall{
      id: "call-public-id",
      tenant_key: @tenant_key,
      flow_id: "flow-public-id",
      flow_revision: 3,
      schema_version: "20260915.01",
      participant_routes: %{},
      entry_caller: "caller",
      entry_receiver: "assistant",
      initial_variables: %{},
      plan: resolved_plan(),
      plan_digest: <<0>>,
      state: :ended,
      room_id: "room-public-id",
      created_at: ~U[2026-09-16 09:00:00Z],
      started_at: ~U[2026-09-16 09:00:01Z],
      ended_at: ~U[2026-09-16 09:01:31Z],
      incarnation_id: "incarnation-public-id",
      terminal_reason: :completed
    }
  end

  defp resolved_plan do
    %ResolvedCallPlan{
      flow_id: "flow-public-id",
      flow_revision: 3,
      schema_version: "20260915.01",
      tenant_id: @tenant_key,
      actor_id: "actor-public-id",
      call_id: "call-public-id",
      room_id: "room-public-id",
      transport: :web,
      entry_caller: "caller",
      entry_receiver: "assistant",
      media_policy: nil,
      participants: %{
        "caller" =>
          participant(
            "caller",
            "caller-runtime",
            :human,
            web_connection(:start_call),
            %Capabilities{speech_to_text: selection(:speech_to_text, "morse", "morse")}
          ),
        "assistant" =>
          participant(
            "assistant",
            "assistant-runtime",
            :agent,
            nil,
            %Capabilities{
              model_inference:
                selection(
                  :model_inference,
                  "google",
                  "gemini-2.5-flash",
                  "private-credential-selector"
                ),
              text_to_speech: selection(:text_to_speech, "morse", "morse")
            },
            prompt: "Help the caller.",
            tools: %{
              "lookup_order" => %ToolBinding{
                name: "lookup_order",
                type: :host,
                conversation_mode: :blocking,
                action: nil,
                remote: nil,
                transfer: nil
              }
            },
            transfers: ["support"]
          ),
        "support" =>
          participant(
            "support",
            "support-runtime",
            :human,
            web_connection(:transfer),
            %Capabilities{}
          )
      },
      transfer_policy: nil,
      call_variables: nil,
      tool_visibility: nil,
      max_duration_ms: 120_000
    }
  end

  defp participant(flow_key, participant_id, kind, connection, capabilities, options \\ []) do
    %Participant{
      flow_key: flow_key,
      participant_id: participant_id,
      activation_id: nil,
      kind: kind,
      description: nil,
      connection: connection,
      transfer_notice: nil,
      prompt: Keyword.get(options, :prompt),
      first_message: nil,
      first_message_text: nil,
      capabilities: capabilities,
      while_present: nil,
      tools: Keyword.get(options, :tools, %{}),
      transfers: Keyword.get(options, :transfers, []),
      transfer_history: nil,
      variable_permissions: nil
    }
  end

  defp selection(kind, provider, model, credential_name \\ nil) do
    %CapabilitySelection{
      kind: kind,
      provider: provider,
      model: model,
      credential_name: credential_name,
      options: %{},
      provider_options: %{}
    }
  end

  defp web_connection(admission) do
    %ConnectionIntent{
      service: :web,
      mode: :receive,
      admission: admission,
      number: nil,
      number_from_variable: nil
    }
  end

  defp usage_report do
    amount = %EffectiveAmount{
      attempt_id: "model-attempt-1",
      capability: :model_inference,
      provider: %ProviderContext{name: "fixture"},
      attribution: %Attribution{participant_id: "assistant-runtime", turn_id: "turn-1"},
      component: "output_tokens",
      unit: :tokens,
      quantity: 42,
      mode: :cumulative,
      status: :final,
      provenance: :provider_reported,
      observation_ids: ["usage-1"],
      included_in: nil
    }

    %UsageReport{amounts: [amount], totals: []}
  end

  defp unavailable(reason), do: %{"state" => "unavailable", "reason" => reason}
end
