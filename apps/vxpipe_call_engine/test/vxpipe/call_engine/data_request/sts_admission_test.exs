defmodule Vxpipe.CallEngine.DataRequest.STSAdmissionTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech
  alias Vxpipe.CallEngine.MediaPolicy.Effective
  alias Vxpipe.CallEngine.Speech.PrivateInit
  alias Vxpipe.CallEngine.{TestAudioOutputSink, TestNativeDataRequest}
  alias Vxpipe.Providers.MorseCode.STSSession

  for control <- ["hybrid", "external"] do
    @control control
    test "#{@control} input distinguishes trailing silence from an outstanding speech reply" do
      cap = start_capability(@control)
      assert :ok = SpeechToSpeech.push_audio(cap, "caller", :binary.copy(<<0, 0>>, 160))
      dispatch(cap, "first")
      assert_receive {:vxpipe_data_dispatch, ^cap, "first", :started}
      dispatch(cap, "first")
      dispatch(cap, "second")
      assert_receive {:vxpipe_data_dispatch, ^cap, "first", :started}
      assert_receive {:vxpipe_data_dispatch, ^cap, "second", :deferred}
      assert_receive {:vxpipe_sts_turn_started, ^cap, "intake", turn, _}
      assert_receive {:test_audio_output_finish, sink, _}, 2_000
      :ok = TestAudioOutputSink.playback_progress(sink, 20, 1_020)
      :ok = TestAudioOutputSink.playback_completed(sink)
      assert_receive {:vxpipe_sts_turn_completed, ^cap, "intake", ^turn, _}
      dispatch(cap, "second")
      assert_receive {:vxpipe_data_dispatch, ^cap, "second", :started}
      assert_receive {:vxpipe_sts_turn_started, ^cap, "intake", _, _}
      refute_received {:vxpipe_sts_input_event, _, _}
    end
  end

  for mode <- ["external", "hybrid"] do
    @mode mode
    test "#{mode} caller activity held by the wait cannot block private resumption" do
      cap = start_capability(@mode)
      send(cap, {:vxpipe_data_wait_gate, self(), "original", "first", :begin})
      send(cap, {:vxpipe_data_wait_gate, self(), "retired", "first", :end})
      send(cap, {:vxpipe_data_wait_gate, self(), "original", "another", :end})
      assert {:error, :held} = SpeechToSpeech.push_text(cap, "HELLO")
      assert :ok = SpeechToSpeech.input_activity(cap, :started)
      assert :ok = SpeechToSpeech.push_audio(cap, "caller", :binary.copy(<<127, 17>>, 160))
      assert :sys.get_state(cap).activity_admission == :suppressed
      send(cap, {:vxpipe_data_wait_gate, self(), "original", "first", :end})
      dispatch(cap, "first")
      assert_receive {:vxpipe_data_dispatch, ^cap, "first", :started}
      assert :ok = SpeechToSpeech.input_activity(cap, :ended)
      assert :sys.get_state(cap).activity_admission == :idle
      refute_received {:vxpipe_sts_input_event, _, _}
    end
  end

  test "an uncertain provider submission is consumed once and never retried" do
    alias Vxpipe.CallEngine.Capability.SpeechToSpeech.DataEvents
    state = %{data_events: %{}}

    for reason <- [:session_failed, :closed, :command_timeout] do
      assert {:lost, next} = DataEvents.submitted({:error, reason}, state, "event")
      assert next.data_events["event"] == :lost
    end

    for reason <- [:busy, :held] do
      assert {:deferred, ^state} = DataEvents.submitted({:error, reason}, state, "event")
    end
  end

  test "a lost acknowledgement remains lost on internal redelivery" do
    alias Vxpipe.CallEngine.Capability.SpeechToSpeech.DataEvents
    cap = start_capability("provider")

    :sys.replace_state(cap, fn state ->
      {:lost, next} = DataEvents.submitted({:error, :session_failed}, state, "event")
      next
    end)

    dispatch(cap, "event")
    assert_receive {:vxpipe_data_dispatch, ^cap, "event", :lost}
    refute_received {:vxpipe_sts_turn_started, _, _, _, _}
  end

  test "a replacement activation cannot claim a pending status" do
    cap = start_capability("provider")
    dispatch(cap, "event", "retired")
    assert_receive {:vxpipe_data_dispatch, ^cap, "event", :stale}
    refute_received {:vxpipe_sts_turn_started, _, _, _, _}
  end

  test "an acknowledgement replay cannot rearm a released retry notice" do
    cap = start_capability("provider")
    dispatch(cap, "retry", "original", %{retry_scheduled?: true})
    assert_receive {:vxpipe_data_dispatch, ^cap, "retry", :started}
    assert :sys.get_state(cap).data_retry_id == "retry"
    send(cap, {:vxpipe_retry_done, self(), "retry"})
    assert :sys.get_state(cap).data_retry_id == nil
    dispatch(cap, "retry", "original", %{retry_scheduled?: true})
    assert_receive {:vxpipe_data_dispatch, ^cap, "retry", :started}
    assert :sys.get_state(cap).data_retry_id == nil
  end

  defp dispatch(cap, id, activation \\ "original", extras \\ %{}) do
    notice = %{
      event_id: id,
      activation_id: activation,
      incarnation_id: "room",
      participant_id: "intake",
      caller_id: "caller",
      connection: {"phone", make_ref()}
    }

    send(
      cap,
      {:vxpipe_data_dispatch, self(),
       %{notice: Map.merge(notice, extras), input: TestNativeDataRequest.response()}}
    )
  end

  defp start_capability(control) do
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    {:ok, private} = PrivateInit.open([], 5_000)

    policy = %Effective{
      audio_routes: :unrestricted,
      transcript_routes: :unrestricted,
      record_audio: true,
      save_transcripts: true
    }

    tree =
      start_supervised!(
        {SpeechToSpeech.Tree,
         owner: self(),
         agent_id: "intake",
         human_id: "caller",
         activation_id: "original",
         frame_identity: %{incarnation_id: "room", connection_id: "phone"},
         provider: {STSSession, [turn_control: control]},
         provider_private: private,
         sink: sink,
         policy: policy}
      )

    cap = SpeechToSpeech.Tree.capability(tree)
    assert_receive {:vxpipe_sts_ready, ^cap}, 1_000
    cap
  end
end
