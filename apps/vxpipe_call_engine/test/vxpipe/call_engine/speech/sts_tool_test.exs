defmodule Vxpipe.CallEngine.Speech.STSToolTest do
  use ExUnit.Case, async: true
  @moduletag :capture_log

  alias Vxpipe.CallEngine.Provider.MorseCodeSTS.Session, as: MorseSTS
  alias Vxpipe.CallEngine.Speech.{CapabilityTree, Event, Session}

  test "explicit text can trigger a bounded tool call that accepts one result" do
    session = start_session()
    assert :ok = Session.push_text(session, "TOOL echo {\"text\":\"hi\"}")

    assert_receive {:vxpipe_speech, %Event{session: ^session, kind: :input_submitted} = submitted}
    assert :ok = Session.ack(session, submitted)

    assert_receive {:vxpipe_speech,
                    %Event{session: ^session, kind: :input_transcript} = transcript}

    assert :ok = Session.ack(session, transcript)

    assert_receive {:vxpipe_speech, %Event{session: ^session, kind: :tool_call} = call}
    assert :ok = Session.ack(session, call)
    assert call.tool_name == "echo"

    assert_receive {:vxpipe_speech, %Event{session: ^session, kind: :turn_ended} = ended}
    assert :ok = Session.ack(session, ended)

    provider = Session.provider(session)
    assert :ok = MorseSTS.send_tool_result(provider, call.call_ref, %{"ok" => true})

    assert :ok = Session.push_text(session, "STATUS")
    assert_receive {:vxpipe_speech, %Event{session: ^session, kind: :input_submitted} = next}
    assert :ok = Session.ack(session, next)
  end

  for {retry?, announcement} <- [{false, "CHECKING"}, {true, "RETRYING"}] do
    test "an accepted lookup says #{announcement} without inventing caller input" do
      session = start_session()
      assert :ok = Session.push_text(session, "TOOL data_request {}")

      for kind <- [:input_submitted, :input_transcript] do
        assert_receive {:vxpipe_speech, %Event{session: ^session, kind: ^kind} = event}
        assert :ok = Session.ack(session, event)
      end

      assert_receive {:vxpipe_speech,
                      %Event{session: ^session, kind: :tool_call, call_ref: ref} = tool}

      assert :ok = Session.ack(session, tool)
      assert_receive {:vxpipe_speech, %Event{session: ^session, kind: :turn_ended} = ended}
      assert :ok = Session.ack(session, ended)
      result = %{"status" => "requested", "retry" => unquote(retry?)}
      assert :ok = Session.send_tool_result(session, ref, result)

      assert_receive {:vxpipe_speech,
                      %Event{
                        session: ^session,
                        kind: :tool_reply_started,
                        request_ref: ^ref,
                        turn_ref: turn
                      } = started}

      assert :ok = Session.ack(session, started)
      assert {:ok, _} = Session.admit_output(session, turn)

      assert_receive {:vxpipe_speech,
                      %Event{
                        session: ^session,
                        kind: :output_transcript,
                        text: unquote(announcement)
                      } = spoken}

      assert :ok = Session.ack(session, spoken)

      for kind <- [:turn_ended, :input_transcript, :input_submitted],
          do: refute_received({:vxpipe_speech, %Event{session: ^session, kind: ^kind}})
    end
  end

  test "only the current tool command can start one legacy reply" do
    alias Vxpipe.CallEngine.Speech.STSInput
    ref = make_ref()
    event = %Event{kind: :tool_reply_started, request_ref: ref, turn_ref: make_ref()}
    state = %{input: %{command: %{operation: {:tool_result, ref, %{}}}}}

    assert {:error, :stale_request} =
             STSInput.accept_start(%{event | request_ref: make_ref()}, state)

    assert {:error, :stale_request} =
             STSInput.accept_start(%{event | kind: :opening_started}, state)

    assert {:ok, ^event, next} = STSInput.accept_start(event, state)
    assert {:error, :stale_request} = STSInput.accept_start(event, next)
  end

  test "unknown tool associations cannot accept results" do
    session = start_session()
    provider = Session.provider(session)
    assert {:error, :stale_request} = MorseSTS.send_tool_result(provider, make_ref(), %{})
  end

  test "interrupting with a pending tool call cancels it" do
    session = start_session()
    assert :ok = Session.push_text(session, "TOOL echo {\"text\":\"hi\"}")

    assert_receive {:vxpipe_speech, %Event{session: ^session, kind: :input_submitted} = submitted}
    assert :ok = Session.ack(session, submitted)

    assert_receive {:vxpipe_speech,
                    %Event{session: ^session, kind: :input_transcript} = transcript}

    assert :ok = Session.ack(session, transcript)

    assert_receive {:vxpipe_speech, %Event{session: ^session, kind: :tool_call} = call}
    assert :ok = Session.ack(session, call)

    assert_receive {:vxpipe_speech, %Event{session: ^session, kind: :turn_ended} = ended}
    assert :ok = Session.ack(session, ended)

    provider = Session.provider(session)
    assert :ok = MorseSTS.interrupt(provider, call.turn_ref)

    assert_receive {:vxpipe_speech, %Event{session: ^session, kind: :interrupted} = interrupted}
    assert :ok = Session.ack(session, interrupted)

    assert_receive {:vxpipe_speech, %Event{session: ^session, kind: :tool_cancelled} = cancelled}
    assert :ok = Session.ack(session, cancelled)
    assert cancelled.call_ref == call.call_ref
  end

  defp start_session do
    scope =
      start_supervised!(Supervisor.child_spec({CapabilityTree, owner: self()}, id: make_ref()))

    {:ok, session, :starting} =
      Session.start(CapabilityTree.scope(scope), provider: MorseSTS, owner: self())

    assert_receive {:vxpipe_speech, %Event{session: ^session, kind: :ready}} = message, 5_000
    send(self(), message)
    assert_receive {:vxpipe_speech, %Event{session: ^session, kind: :ready} = ready}, 5_000
    assert :ok = Session.ack(session, ready)
    session
  end
end
