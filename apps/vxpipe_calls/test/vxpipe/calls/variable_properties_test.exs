defmodule Vxpipe.Calls.VariablePropertiesTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{CallTimeline, VariableProperties}

  @definitions %{
    sections: %{
      "crm" => %{schema: %{"properties" => %{"found" => %{}, "id" => %{}}}},
      "profile" => %{
        schema: %{
          "properties" => %{
            "tier.name" => %{},
            "tier" => %{"properties" => %{"name" => %{}}}
          }
        }
      }
    }
  }

  @first %{
    source: :dtmf,
    event_id: "key",
    section: "crm",
    changed_paths: [["id"]],
    global_revision: 1
  }
  @response %{
    source: :data_request,
    id: "response",
    event_id: "event",
    request_id: "tool",
    global_revision: 2,
    changed_paths_by_section: %{
      "crm" => [["found"]],
      "profile" => [["tier.name"], ["tier", "name"]]
    }
  }
  @later %{
    source: :api,
    id: "api",
    event_id: "edit",
    global_revision: 3,
    changed_paths_by_section: %{"profile" => [["tier", "name"]]}
  }
  @facts [
    %{kind: :keypad_pressed, id: "keypress", payload: %{"event_id" => "key"}},
    %{
      kind: :tool_call_started,
      participant_id: nil,
      activation_id: nil,
      command_id: nil,
      tool_call_id: "tool"
    }
  ]

  test "a live or archived response links all changed leaves and later edits move only their own link" do
    targets = CallTimeline.targets(@facts, [@first, @response, @later])
    links = project(targets)

    assert links[{"crm", ["id"]}] == %{
             "source" => "dtmf",
             "event_id" => "key",
             "conversation_item_id" => "keypress"
           }

    shared = %{
      "source" => "data_request",
      "event_id" => "event",
      "conversation_item_id" => "response"
    }

    assert links[{"crm", ["found"]}] == shared
    assert links[{"profile", ["tier.name"]}] == shared

    assert links[{"profile", ["tier", "name"]}] == %{
             "source" => "api",
             "event_id" => "edit",
             "conversation_item_id" => "api"
           }
  end

  test "missing, hidden, mismatched and unrelated targets preserve provenance without guessing an item" do
    for visible <- [
          [],
          [%{@response | event_id: "other"}],
          [%{@response | source: :api}],
          [%{@response | global_revision: 4}]
        ] do
      links = project(CallTimeline.targets(@facts, visible))

      assert links[{"crm", ["found"]}] == %{
               "source" => "data_request",
               "event_id" => "event",
               "conversation_item_id" => nil
             }
    end
  end

  defp project(targets) do
    history = %{snapshots: [@later, @first, @response, %{global_revision: 0}]}

    for {name, fields} <- VariableProperties.project(@definitions, history, targets),
        field <- fields,
        into: %{} do
      {{name, field["path"]}, field["last_setter"]}
    end
  end
end
