defmodule Vxpipe.CallEngine.DataRequest.NativeCueTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.RoomAuthority.{DataWait, NativeCue}
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.DataOutput

  test "a queued burst discarded before playback cannot strand an already played announcement" do
    turn = make_ref()
    output = %{provider_turn: turn, owner_sequence: 4}

    state = %{
      data_wait_id: "request",
      data_output_sequence: 4,
      owner: self(),
      active_output: nil,
      pending_turns: [:not_yet_playing],
      provider: __MODULE__
    }

    DataOutput.settled(state, output, 300)
    assert_receive {:data_output, probe, false, delay}, 300
    refute_received {:vxpipe_sts_data_reply, _, _, _, _}

    DataOutput.check(state, probe, false, 250)
    DataOutput.check(%{state | pending_turns: [], data_output_sequence: 5}, probe, false, delay)
    refute_received {:vxpipe_sts_data_reply, _, _, _, _}

    DataOutput.check(%{state | pending_turns: []}, probe, false, delay)
    assert_received {:vxpipe_sts_data_reply, _, "request", {:played, ^turn, 4}, 300}
  end

  test "an accepted result can only claim a subsequent turn from its own capability" do
    call = make_ref()
    prior = %{provider_turn: make_ref(), source_sequence: 4, agent_id: "agent"}
    turn = %{prior | source_sequence: 5}

    state = %{
      speech_to_speech_capability: %{pid: self(), activation_id: "original"},
      data_wait: %DataWait{
        activation_id: "original",
        id: "request",
        participant_id: "agent",
        cue: %NativeCue{pid: self(), call: call}
      },
      data_deadlines: %{},
      data_events: []
    }

    assert NativeCue.started(state, prior) == state
    assert NativeCue.accepted(state, nil, "request", call, 4) == state
    assert NativeCue.accepted(state, self(), "previous", call, 4) == state
    assert NativeCue.accepted(state, self(), "request", make_ref(), 4) == state
    replaced = put_in(state.speech_to_speech_capability.activation_id, "replacement")
    assert NativeCue.accepted(replaced, self(), "request", call, 4) == replaced

    ready = NativeCue.accepted(state, self(), "request", call, 4)
    late = put_in(ready.speech_to_speech_capability.activation_id, "replacement")
    assert NativeCue.started(late, turn) == late
    assert NativeCue.started(ready, prior) == ready
    assert NativeCue.started(ready, %{turn | agent_id: "other"}) == ready
    speaking = NativeCue.started(ready, turn)
    assert speaking != ready
    stale = put_in(speaking.speech_to_speech_capability.activation_id, "replacement")
    assert NativeCue.completed(stale, turn, 0) == stale

    assert %{data_wait: %{cue: nil, id: "request", audible?: false}} =
             NativeCue.reconcile(stale, stale.data_wait)

    assert NativeCue.completed(speaking, prior, 200) == speaking
    assert NativeCue.completed(speaking, %{turn | provider_turn: make_ref()}, 200) == speaking
    assert %{data_wait: %{cue: nil, audible?: false}} = NativeCue.completed(speaking, turn, 0)
  end
end
