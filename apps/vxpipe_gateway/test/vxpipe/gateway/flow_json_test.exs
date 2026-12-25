defmodule Vxpipe.Gateway.FlowJSONTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Gateway.FlowJSON

  test "publication status preserves request identity and serializes only reference history" do
    stored =
      struct!(Vxpipe.Calls.FlowRevision, %{
        tenant_key: "tenant",
        flow_id: "123",
        revision: 9,
        schema_version: "20261004.01",
        flow_definition: %{},
        source_digest: "digest",
        compiled_metadata: %{},
        validation_errors: [],
        routes: [],
        telephony_routes: [],
        published_at: nil,
        inserted_at: ~U[2026-11-17 12:00:00Z],
        publication: %{
          version: 2,
          revision: 7,
          unpublished_changes: false,
          draft_saved_at: ~U[2026-11-17 12:00:00Z],
          history: [%{version: 2, published_at: ~U[2026-11-17 11:00:00Z]}]
        }
      })

    result = FlowJSON.write_revision(stored)
    assert result.revision == 9
    refute result.published
    assert result.validation_warnings == []

    assert result.publication == %{
             timezone: "UTC",
             version: 2,
             revision: 7,
             unpublished_changes: false,
             draft_saved_at: "2026-11-17T12:00:00Z",
             history: [%{version: 2, published_at: "2026-11-17T11:00:00Z"}]
           }
  end

  test "a recording warning survives the write projection without blocking publish" do
    warning = %{
      "code" => "recording_unavailable",
      "path" => ["media_policy", "record_audio"],
      "reason" => "Recording was requested but this installation has no recording storage."
    }

    stored =
      struct!(Vxpipe.Calls.FlowRevision, %{
        tenant_key: "tenant",
        flow_id: "123",
        revision: 9,
        schema_version: "20261004.01",
        flow_definition: %{},
        source_digest: "digest",
        compiled_metadata: %{},
        validation_errors: [],
        validation_warnings: [warning],
        routes: [],
        telephony_routes: [],
        published_at: DateTime.utc_now(),
        inserted_at: ~U[2026-11-17 12:00:00Z],
        publication: nil
      })

    result = FlowJSON.write_revision(stored)
    assert result.published
    assert result.validation_warnings == [warning]
  end

  test "revision fetch projects every recognized draft issue without private data" do
    first =
      Vxpipe.CallEngine.Error.new(:missing_model_selection, "private-message",
        details: %{
          "path" => ["defaults", "capabilities", "decisions"],
          "reason" => "agent requires decisions for guardrails.",
          "consumer" => "agent",
          "purpose" => "guardrails",
          "secret" => "private-secret"
        }
      )

    second =
      Vxpipe.CallEngine.Error.new(:opening_model_conflict, "private-message",
        details: %{
          "path" => ["opening_audio", "type"],
          "reason" => "Text opening audio requires text-to-speech in the call defaults.",
          "secret" => "private-secret"
        }
      )

    errors = [Vxpipe.CallEngine.Error.to_public(first), Vxpipe.CallEngine.Error.to_public(second)]

    stored =
      struct!(Vxpipe.Calls.FlowRevision, %{
        tenant_key: "tenant",
        flow_id: "123",
        revision: 4,
        schema_version: "20261004.01",
        flow_definition: %{},
        source_digest: "digest",
        compiled_metadata: %{},
        validation_errors: errors,
        routes: [],
        telephony_routes: [],
        published_at: nil,
        inserted_at: ~U[2026-11-17 12:00:00Z],
        publication: nil
      })

    assert [
             %{code: "missing_model_selection", path: ["defaults", "capabilities", "decisions"]},
             %{code: "opening_model_conflict", path: ["opening_audio", "type"]}
           ] = FlowJSON.write_revision(stored).validation_errors

    assert [
             %{code: "missing_model_selection", path: ["defaults", "capabilities", "decisions"]},
             %{code: "opening_model_conflict", path: ["opening_audio", "type"]}
           ] =
             FlowJSON.read(%{flow: stored, latest_revision: 4, published_revision: nil}).flow.validation_errors

    assert {409, error} = Vxpipe.Calls.FlowErrors.response({:flow_not_publishable, errors})
    assert error.code == "flow_not_publishable"
    assert length(error.validation_errors) == 2
    refute inspect(error) =~ "private"
  end
end
