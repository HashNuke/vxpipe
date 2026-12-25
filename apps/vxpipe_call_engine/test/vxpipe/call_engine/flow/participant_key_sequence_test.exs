defmodule Vxpipe.CallEngine.Flow.ParticipantKeySequenceTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.FlowDefinition
  alias Vxpipe.CallEngine.Flow.ParticipantKeySequence

  test "generated numbers recognize p1..pN and ignore historical strings" do
    assert {:ok, 1} = ParticipantKeySequence.generated_number("p1")
    assert {:ok, 42} = ParticipantKeySequence.generated_number("p42")
    assert :error = ParticipantKeySequence.generated_number("p0")
    assert :error = ParticipantKeySequence.generated_number("p01")
    assert :error = ParticipantKeySequence.generated_number("caller")
    assert :error = ParticipantKeySequence.generated_number("room")
    assert :error = ParticipantKeySequence.generated_number("p9007199254740992")
    assert ParticipantKeySequence.max() == 9_007_199_254_740_991
  end

  test "editable source accepts a covering watermark and preserves holes" do
    source =
      flow_input()
      |> Map.put(:participant_key_sequence, 5)
      |> put_in([:participants, "p5"], agent())

    assert {:ok, flow} = FlowDefinition.new(source, resource_id: "flow", revision: 1)
    assert flow.participant_key_sequence == 5
  end

  test "editable source rejects a watermark below occupied refs" do
    source =
      flow_input()
      |> Map.put(:participant_key_sequence, 1)
      |> put_in([:participants, "p5"], agent())

    assert {:error, error} = FlowDefinition.new(source, resource_id: "flow", revision: 1)
    assert error.details["path"] == ["participant_key_sequence"]
  end

  test "editable source rejects out-of-range and non-integer watermarks" do
    for bad <- [nil, -1, 9_007_199_254_740_992, "3", 1.5, true] do
      source = Map.put(flow_input(), :participant_key_sequence, bad)
      assert {:error, error} = FlowDefinition.new(source, resource_id: "flow", revision: 1)
      assert error.details["path"] == ["participant_key_sequence"]
    end
  end

  test "historical grammar keeps its read-only contract" do
    source =
      flow_input()
      |> Map.put(:schema_version, "20261004.01")
      |> Map.put(:participant_key_sequence, 1)

    assert {:error, error} = FlowDefinition.new(source, resource_id: "flow", revision: 1)
    assert error.details["path"] == ["schema_version"]
  end

  defp flow_input do
    %{
      schema_version: "20261128.01",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{model_type: "llm", capabilities: %{}},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "assistant" => %{type: "agent", prompt: "Help the caller."}
      }
    }
  end

  defp agent, do: %{type: "agent", prompt: "Help the caller."}
end
