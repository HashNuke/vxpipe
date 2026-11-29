defmodule Vxpipe.Providers.Soniox.STTTurnsTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Providers.Soniox.STTTurns

  test "replaces provisional suffix, commits only at endpoint, carries following words into a new turn" do
    assert {:ok, state, [{:speech_started, first}, {:transcript, update}]} =
             feed(STTTurns.new(), [{"I", true}, {" may", false}])

    assert update[:text] == "I may"
    assert {:ok, state, [{:transcript, update}]} = feed(state, [{" might", true}, {" go", false}])
    assert update[:text] == "I might go"

    assert {:ok, state, [{:turn_ended, final}, {:speech_started, second}, {:transcript, next}]} =
             feed(state, [{" stay.", true}, {"<end>", true}, {"Next", true}])

    assert final[:text] == "I might stay."
    assert first[:turn_ref] == final[:turn_ref]
    assert second[:turn_ref] != first[:turn_ref]
    assert next[:text] == "Next"

    assert {:ok, _, [{:turn_ended, last}]} =
             feed(state, [{"<fin>", true}, {"<end>", true}, {"<end>", true}])

    assert last[:turn_ref] == second[:turn_ref]
  end

  test "ignores empty updates and rejects malformed tokens and unbounded turns" do
    state = STTTurns.new()
    assert {:ok, ^state, []} = feed(state, [])
    assert {:error, :invalid_message} = STTTurns.advance(state, [%{"text" => "bad"}])
    assert {:error, :invalid_message} = feed(state, [{String.duplicate("x", 65_537), true}])
  end

  defp feed(state, pairs),
    do:
      STTTurns.advance(
        state,
        Enum.map(pairs, fn {text, final} -> %{"text" => text, "is_final" => final} end)
      )
end
