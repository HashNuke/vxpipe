defmodule Vxpipe.Persistence.CredentialVerificationLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.MCP.OAuthAttemptStore
  @moduletag :laws

  # Snapshot the non-consuming verification shared by verification and OAuth claim.
  @record %{
    binding: %{"generation" => 1},
    expires_at: ~U[2026-01-01 00:00:00Z],
    state_digest: "digest"
  }
  @payload %{
    "binding" => @record.binding,
    "expires_at" => DateTime.to_unix(@record.expires_at, :microsecond),
    "state_digest" => Base.encode64(@record.state_digest)
  }
  @valid OAuthAttemptStore.matches_binding?(@record, @payload)
  @reject_all Enum.all?(Map.keys(@payload), fn key ->
                not OAuthAttemptStore.matches_binding?(@record, Map.delete(@payload, key))
              end)
  laws "OAuth restore integrity" do
    law(valid_binding(), expects: @valid == true)
    law(all_fields_required(), expects: @reject_all == true)
  end
end
