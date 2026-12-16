defmodule Vxpipe.Calls.VariableActivityTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{CallTimeline, VariableActivity, VariableSnapshot, VariableSnapshotHistory}

  @definitions %{
    sections: %{
      "crm" => %{schema: %{"properties" => %{"found" => %{}, "id" => %{}}}},
      "profile" => %{
        schema: %{
          "properties" => %{"tier" => %{"properties" => %{"name" => %{}}}, "tier.name" => %{}}
        }
      }
    }
  }
  @id "84c6848e-dab5-4807-92e2-d38fb3b41cdb"

  test "one negative response describes only the changed leaves from its own revision" do
    first = response()

    later = %{
      first
      | source: :api,
        global_revision: 3,
        event_id: "edited",
        id: "last",
        success: nil,
        request_id: nil,
        changed_paths_by_section: %{"profile" => [["tier.name"]]},
        sections: put_in(first.sections, ["profile", :value, "tier.name"], nil)
    }

    history = %VariableSnapshotHistory{snapshots: [later, first], latest: later}
    projection = VariableActivity.project(history, @definitions)
    assert [response, edit] = projection.updates
    payload = response.payload

    assert payload == %{
             "source" => "data_request",
             "global_revision" => 2,
             "event_id" => "received",
             "request_id" => @id,
             "success" => false,
             "changes" => %{
               "crm" => [%{"path" => ["found"], "value" => false}],
               "profile" => [
                 %{"path" => ["tier", "name"], "value" => "gold"},
                 %{"path" => ["tier.name"], "value" => "literal"}
               ]
             }
           }

    assert edit.payload == %{
             "source" => "api",
             "global_revision" => 3,
             "event_id" => "edited",
             "changes" => %{"profile" => [%{"path" => ["tier.name"], "value" => nil}]}
           }

    for source <- [:live, :persisted] do
      assert [
               %{
                 variable_source: :data_request,
                 request_id: @id,
                 success: false,
                 event_id: "received",
                 changed_paths_by_section: groups,
                 source: ^source
               }
             ] =
               CallTimeline.project([], [first], source: source)

      assert groups == first.changed_paths_by_section
    end
  end

  test "filter the activity and private snapshot together, withholding a partially visible verdict" do
    first = response()
    limited = %{sections: %{"profile" => %{schema: %{"properties" => %{"tier.name" => %{}}}}}}
    history = %VariableSnapshotHistory{snapshots: [first], latest: first}
    projection = VariableActivity.project(history, limited)
    assert [activity] = projection.updates
    item = projection.history.latest
    assert item.sections == %{"profile" => %{revision: 2, value: %{"tier.name" => "literal"}}}
    assert item.changed_paths_by_section == %{"profile" => [["tier.name"]]}
    payload = activity.payload
    refute Map.has_key?(payload, "success")
    refute Map.has_key?(payload, "decision_cleared")
    refute JSON.encode!(payload) =~ "gold"
    assert VariableActivity.project(history, %{sections: %{}}).updates == []
    assert VariableActivity.project(history, nil).updates == []
  end

  for source <- [:model, :dtmf] do
    test "#{source} paths and values follow the same declarations before and after the first callback" do
      original = response()

      restricted = %{
        sections: %{"profile" => %{schema: %{"properties" => %{"tier.name" => %{}}}}}
      }

      earlier = %{
        original
        | source: unquote(source),
          id: "local",
          global_revision: 1,
          request_id: nil,
          success: nil,
          section: "profile",
          section_revision: 1,
          changed_paths_by_section: nil,
          changed_paths: [["tier", "name"], ["tier.name"]],
          event_id: "local-event",
          command_id: "local-command",
          correlation_id: "local-correlation",
          participant_id: "agent",
          activation_id: "activation",
          source_participant_id: "caller"
      }

      for later <- [[], [original]] do
        snapshots = [earlier | later]
        history = %VariableSnapshotHistory{snapshots: snapshots, latest: List.last(snapshots)}
        projection = VariableActivity.project(history, restricted)
        assert [local | _] = projection.visible_snapshots
        assert local.event_id == "local-event"
        assert local.changed_paths == [["tier.name"]]

        assert local.sections == %{
                 "profile" => %{revision: 2, value: %{"tier.name" => "literal"}}
               }

        # Older participant writes have no changed paths. Preserve their
        # provenance only when their original section is fully visible.
        legacy = %{earlier | changed_paths: nil}
        older = %{history | snapshots: [legacy], latest: legacy}
        assert [^legacy] = VariableActivity.project(older, @definitions).visible_snapshots
        limited = VariableActivity.project(older, restricted)
        assert limited.visible_snapshots == []
        assert limited.history.latest.event_id == nil
        assert limited.history.latest.sections == local.sections

        hidden = %{earlier | section: "crm", changed_paths: [["found"]]}
        history = %{history | snapshots: [hidden | later], latest: List.last([hidden | later])}
        projection = VariableActivity.project(history, restricted)
        assert length(projection.visible_snapshots) == length(later)
        [item | _] = projection.history.snapshots
        assert item.source == nil
        assert item.event_id == nil
        assert item.command_id == nil
        assert item.changed_paths == nil
        refute Map.has_key?(item.sections, "crm")
      end
    end
  end

  test "an untouched section stays unset while another section receives a response" do
    item = %{response() | changed_paths_by_section: %{"crm" => [["found"]]}}
    item = put_in(item.sections["profile"], %{revision: 0, value: nil})
    history = %VariableSnapshotHistory{snapshots: [item], latest: item}
    projection = VariableActivity.project(history, @definitions)
    assert projection.history.latest.sections["profile"].value == nil
    assert [%{payload: %{"success" => false}}] = projection.updates
  end

  test "a visible no-op alongside wholly hidden changes cannot reveal the response" do
    item = response()

    item = %{
      item
      | changed_paths_by_section: %{"crm" => [], "other" => [["secret"]]},
        sections: Map.put(item.sections, "other", %{revision: 1, value: %{"secret" => true}})
    }

    history = %VariableSnapshotHistory{snapshots: [item], latest: item}
    projection = VariableActivity.project(history, @definitions)
    assert projection.updates == []
    assert projection.visible_snapshots == []
    assert projection.history.latest.request_id == nil
    assert projection.history.latest.sections["crm"] == item.sections["crm"]
  end

  test "a declared open object or list is a single visible leaf, even for nested changes" do
    schema = %{
      "type" => "object",
      "properties" => %{
        "meta" => %{"type" => ["object", "null"]},
        "entries" => %{"type" => "array"},
        "contacts" => %{"type" => "array", "items" => %{"properties" => %{"name" => %{}}}}
      }
    }

    definitions = %{
      sections: %{"crm" => %{schema: schema}, "empty" => %{schema: %{"type" => "object"}}}
    }

    meta = %{"id" => 1, "detail" => %{"level" => "gold"}}
    entries = [%{"key" => "value"}]
    values = %{"meta" => meta, "entries" => entries, "contacts" => [%{"name" => "Sam"}]}

    item = %{
      response()
      | sections: %{
          "empty" => %{revision: 1, value: %{"hidden" => 1}},
          "crm" => %{revision: 1, value: values}
        },
        changed_paths_by_section: %{
          "crm" => [["entries"], ["meta", "detail", "level"], ["meta", "id"]]
        }
    }

    history = %VariableSnapshotHistory{snapshots: [item], latest: item}
    projection = VariableActivity.project(history, definitions)
    assert [visible] = projection.updates
    assert projection.history.latest.sections["empty"].value == %{}
    assert projection.history.latest.sections["crm"].value == values

    assert %{
             "changes" => %{
               "crm" => [
                 %{"path" => ["entries"], "value" => ^entries},
                 %{"path" => ["meta"], "value" => ^meta}
               ]
             },
             "success" => false
           } = visible.payload

    targets = CallTimeline.targets([], projection.updates)
    props = Vxpipe.Calls.VariableProperties.project(definitions, projection.history, targets)

    assert %{"path" => ["meta"], "last_setter" => %{"event_id" => "received"}} =
             List.last(props["crm"])

    # An unobserved edit to an opaque object must invalidate its old link.
    later = %{
      item
      | global_revision: 4,
        id: "last",
        event_id: "edited",
        changed_paths_by_section: %{"crm" => [["contacts"]]},
        sections:
          item.sections
          |> put_in(["crm", :value, "meta", "id"], 2)
          |> put_in(["crm", :value, "contacts"], [%{"name" => "Pat", "secret" => "hidden"}])
    }

    changed =
      VariableActivity.project(%{history | snapshots: [item, later], latest: later}, definitions)

    assert [_, edited] = changed.updates
    assert %{"changes" => %{"crm" => [%{"value" => [%{"name" => "Pat"}]}]}} = edited.payload
    refute Map.has_key?(edited.payload, "success")
    refute Map.has_key?(hd(changed.history.latest.sections["crm"].value["contacts"]), "secret")
    props = Vxpipe.Calls.VariableProperties.project(definitions, changed.history, targets)
    assert %{"path" => ["meta"], "last_setter" => nil} = List.last(props["crm"])
  end

  test "adding or removing a hidden array field never reassigns the visible array" do
    schema = %{
      "properties" => %{
        "contacts" => %{"type" => "array", "items" => %{"properties" => %{"name" => %{}}}},
        "found" => %{"type" => "boolean"}
      }
    }

    definitions = %{sections: %{"crm" => %{schema: schema}}}
    contact = %{"name" => "Sam"}

    update = fn revision, contact ->
      %{
        response()
        | id: "snapshot-#{revision}",
          event_id: "event-#{revision}",
          global_revision: revision,
          sections: %{
            "crm" => %{revision: revision, value: %{"contacts" => [contact], "found" => false}}
          },
          changed_paths_by_section: %{"crm" => [["contacts"]]}
      }
    end

    initial = update.(1, contact)
    adding = update.(2, Map.put(contact, "secret", "private"))
    removing = update.(3, contact)
    history = %VariableSnapshotHistory{snapshots: [removing, adding, initial], latest: removing}
    projection = VariableActivity.project(history, definitions)
    assert [^initial] = projection.visible_snapshots
    assert [%{event_id: "event-1"}] = projection.updates
    targets = CallTimeline.targets([], projection.updates)
    props = Vxpipe.Calls.VariableProperties.project(definitions, projection.history, targets)
    assert [%{"last_setter" => %{"event_id" => "event-1"}} | _] = props["crm"]

    # A missing global revision need not be missing from the current section.
    skipped = %{removing | global_revision: 5}

    gap =
      VariableActivity.project(
        %{history | snapshots: [initial, adding, skipped], latest: skipped},
        definitions
      )

    assert [^initial] = gap.visible_snapshots

    # A real visible edit in the same response keeps only its own attribution.
    edited = %{
      removing
      | changed_paths_by_section: %{"crm" => [["contacts"], ["found"]]},
        success: true
    }

    edited = put_in(edited.sections["crm"].value["found"], true)

    projection =
      VariableActivity.project(
        %{history | snapshots: [initial, adding, edited], latest: edited},
        definitions
      )

    assert [_, %{payload: payload}] = projection.updates
    assert payload["changes"] == %{"crm" => [%{"path" => ["found"], "value" => true}]}
    refute Map.has_key?(payload, "success")

    for source <- [:model, :dtmf] do
      local = %{
        adding
        | source: source,
          request_id: nil,
          success: nil,
          section: "crm",
          changed_paths_by_section: nil,
          changed_paths: [["contacts"]]
      }

      projection =
        VariableActivity.project(
          %{history | snapshots: [initial, local], latest: local},
          definitions
        )

      assert [^initial] = projection.visible_snapshots
    end
  end

  test "an authorized no-op remains a response without reattributing unchanged leaves" do
    item = %{response() | changed_paths_by_section: %{"crm" => []}}
    history = %VariableSnapshotHistory{snapshots: [item], latest: item}
    assert [visible] = VariableActivity.project(history, @definitions).updates
    assert %{"changes" => %{"crm" => []}, "success" => false} = visible.payload
  end

  test "a removed descendant is shown as cleared even if its parent is now scalar" do
    item = response()
    item = put_in(item.sections["profile"].value["tier"], "none")
    history = %VariableSnapshotHistory{snapshots: [item], latest: item}
    assert [visible] = VariableActivity.project(history, @definitions).updates

    assert %{"path" => ["tier", "name"], "value" => nil} in visible.payload[
             "changes"
           ]["profile"]
  end

  test "a hidden write after an archive gap cannot roll back values or resurrect a stale setter" do
    first = response()

    last = %{
      first
      | id: "last",
        event_id: "hidden",
        global_revision: 4,
        changed_paths_by_section: %{"other" => [["flag"]]},
        sections:
          first.sections
          |> put_in(["profile", :value, "tier.name"], "new")
          |> Map.put("other", %{revision: 1, value: %{"flag" => true}})
    }

    history = %VariableSnapshotHistory{snapshots: [last, first], latest: last}
    projection = VariableActivity.project(history, @definitions)
    assert [%{id: "response"}] = projection.updates
    assert [^first] = projection.visible_snapshots
    assert projection.history.latest.global_revision == 4
    assert projection.history.latest.sections["profile"].value["tier.name"] == "new"
    assert projection.history.latest.event_id == nil
    refute Map.has_key?(projection.history.latest.sections, "other")
    targets = CallTimeline.targets([], projection.updates)
    props = Vxpipe.Calls.VariableProperties.project(@definitions, projection.history, targets)

    assert [%{"last_setter" => %{"event_id" => "received"}}, %{"last_setter" => nil}] =
             props["profile"]
  end

  test "an old link cannot come back when a missing write restores the previous value" do
    first = response()

    changed = %{
      first
      | id: "middle",
        global_revision: 4,
        event_id: "middle",
        changed_paths_by_section: %{"crm" => [["found"]]},
        sections: put_in(first.sections, ["profile", :value, "tier.name"], "new")
    }

    last = %{
      first
      | id: "last",
        global_revision: 6,
        event_id: "last",
        changed_paths_by_section: %{"crm" => [["found"]]}
    }

    for middle <- [changed, %{changed | changed_paths_by_section: %{"invisible" => [["path"]]}}] do
      history = %VariableSnapshotHistory{snapshots: [last, first, middle], latest: last}
      projection = VariableActivity.project(history, @definitions)
      targets = CallTimeline.targets([], projection.updates)
      props = Vxpipe.Calls.VariableProperties.project(@definitions, projection.history, targets)

      assert [%{"last_setter" => %{"event_id" => "received"}}, %{"last_setter" => nil}] =
               props["profile"]
    end
  end

  test "an explicitly cleared leaf and a missing descendant are distinct observations" do
    first = response()
    first = put_in(first.sections["profile"].value["tier"]["name"], nil)

    last = %{
      first
      | id: "last",
        global_revision: 4,
        event_id: "last",
        changed_paths_by_section: %{"crm" => [["found"]]},
        sections: put_in(first.sections, ["profile", :value, "tier"], nil)
    }

    history = %VariableSnapshotHistory{snapshots: [first, last], latest: last}
    projection = VariableActivity.project(history, @definitions)
    targets = CallTimeline.targets([], projection.updates)
    props = Vxpipe.Calls.VariableProperties.project(@definitions, projection.history, targets)

    assert [%{"last_setter" => nil}, %{"last_setter" => %{"event_id" => "received"}}] =
             props["profile"]
  end

  test "a retry clears its own decision without inventing a second callback" do
    first = response()

    reset = %{
      first
      | id: "reset",
        event_id: "clear",
        global_revision: 3,
        success: nil,
        changed_paths_by_section: %{"crm" => [["found"]]},
        sections: put_in(first.sections, ["crm", :value, "found"], nil)
    }

    history = %VariableSnapshotHistory{snapshots: [reset, first], latest: reset}
    projection = VariableActivity.project(history, @definitions)
    assert [received, cleared] = projection.updates
    refute Map.has_key?(received.payload, "decision_cleared")

    assert %{"decision_cleared" => true, "event_id" => "clear", "request_id" => @id} =
             cleared.payload

    targets = CallTimeline.targets([], projection.updates)
    props = Vxpipe.Calls.VariableProperties.project(@definitions, projection.history, targets)
    assert [%{"last_setter" => %{"conversation_item_id" => "reset"}} | _] = props["crm"]
  end

  defp response do
    %VariableSnapshot{
      id: "response",
      tenant_key: "tenant",
      call_id: "call",
      room_id: "room",
      incarnation_id: "one",
      kind: :update,
      source_policy: %{},
      global_revision: 2,
      occurred_at: ~U[2026-02-02 00:01:00Z],
      source: :data_request,
      event_id: "received",
      request_id: @id,
      success: false,
      sections: %{
        "crm" => %{revision: 1, value: %{"found" => false, "id" => "unchanged"}},
        "profile" => %{
          revision: 2,
          value: %{"tier" => %{"name" => "gold"}, "tier.name" => "literal"}
        }
      },
      changed_paths_by_section: %{
        "crm" => [["found"]],
        "profile" => [["tier", "name"], ["tier.name"]]
      }
    }
  end
end
