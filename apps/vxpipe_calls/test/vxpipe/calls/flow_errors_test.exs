defmodule Vxpipe.Calls.FlowErrorsTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.Error
  alias Vxpipe.Calls.FlowErrors

  test "reply configuration errors preserve their location with safe actionable guidance" do
    path = ["participants", "receptionist", "capabilities", "model_inference"]
    details = %{"path" => path, "reason" => "private provider details"}
    error = Error.new(:unsupported_agent_protocol, "private message", details: details)

    for input <- [error, Error.to_public(error)] do
      assert [projected] = FlowErrors.validation_errors([input])
      assert projected.path == path ++ ["model"]
      assert projected.code == "unsupported_call_plan"

      assert projected.reason ==
               "The agent reply configuration could not be validated. Review the highlighted settings."

      refute inspect(projected) =~ "private"
    end
  end

  test "unsupported idle tool errors point to tools" do
    error =
      Error.new(:unsupported_agent_protocol, "private",
        details: %{
          "path" => ["participants", "assistant", "tools"]
        }
      )

    assert {422, projected} = FlowErrors.response(error)
    assert projected.path == ["participants", "assistant", "tools"]
    assert projected.reason =~ "Idle"
  end

  test "credential errors identify each consumer without exposing private lookup details" do
    error =
      Error.new(:provider_credential_unavailable, "private provider reply",
        details: %{
          "path" => ["defaults", "capabilities", "text_to_speech"],
          "consumers" => [
            %{"owner" => "agent", "purpose" => "agent_reply"},
            %{"owner" => "agent", "purpose" => "first_message"},
            %{"owner" => "reception", "unexpected" => "private"}
          ]
        }
      )

    assert {422, issue} = FlowErrors.response(error)

    assert issue.reason ==
             "No usable credential is available for this provider. Required by agent, reception."

    refute inspect(issue) =~ "private"
  end

  test "draft issues project every recognized editable error without private data" do
    missing =
      Error.new(:missing_model_selection, "private-message",
        details: %{
          "path" => ["defaults", "capabilities", "text_to_speech"],
          "reason" => "agent requires text_to_speech for agent replies.",
          "consumer" => "agent",
          "purpose" => "agent_reply",
          "secret" => "private-secret"
        }
      )

    opening =
      Error.new(:opening_model_conflict, "private-message",
        details: %{
          "path" => ["opening_audio", "type"],
          "reason" => "Text opening audio requires text-to-speech in the call defaults.",
          "secret" => "private-secret"
        }
      )

    stored = [Error.to_public(missing), Error.to_public(opening)]

    assert [first, second] = FlowErrors.validation_errors(stored)
    assert first.code == "missing_model_selection"
    assert first.path == ["defaults", "capabilities", "text_to_speech"]
    assert first.reason == "agent requires text_to_speech for agent replies."
    assert second.code == "opening_model_conflict"
    assert second.path == ["opening_audio", "type"]
    assert is_binary(second.reason) and second.reason != ""
    refute inspect([first, second]) =~ "private"

    assert [first_struct, second_struct] =
             FlowErrors.validation_errors([missing, opening])

    assert first_struct.code == "missing_model_selection"
    assert second_struct.code == "opening_model_conflict"
    refute inspect([first_struct, second_struct]) =~ "private"

    assert {409, error} = FlowErrors.response({:flow_not_publishable, stored})
    assert error.code == "flow_not_publishable"
    assert error.path == first.path
    assert error.reason == first.reason
    assert error.validation_errors == [first, second]
    refute inspect(error) =~ "private"
  end

  test "entry opening without a voice projects its editable path and aligned reason" do
    reason =
      "Choose an Entry voice or set Call settings → Models → Text-to-Speech for the spoken opening."

    opening =
      Error.new(:missing_model_selection, "private-message",
        details: %{
          "path" => ["participants", "__entry__", "opening"],
          "reason" => reason,
          "consumer" => "__entry__",
          "purpose" => "opening",
          "secret" => "private-secret"
        }
      )

    stored = [Error.to_public(opening)]

    assert [projected] = FlowErrors.validation_errors(stored)
    assert projected.code == "missing_model_selection"
    assert projected.path == ["participants", "__entry__", "opening"]
    assert projected.reason == reason
    refute inspect(projected) =~ "private"

    assert [from_struct] = FlowErrors.validation_errors([opening])
    assert from_struct.code == "missing_model_selection"
    assert from_struct.path == ["participants", "__entry__", "opening"]
    assert from_struct.reason == reason
    refute inspect(from_struct) =~ "private"

    assert {409, error} = FlowErrors.response({:flow_not_publishable, stored})
    assert error.code == "flow_not_publishable"
    assert error.path == ["participants", "__entry__", "opening"]
    assert error.reason == reason
    assert error.validation_errors == [projected]
    refute inspect(error) =~ "private"
  end
end
