defmodule Vxpipe.Calls.DemoSamplesTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{DemoSamples, InstallationOperator}
  alias Vxpipe.Identity.Principal

  @tenant "DEMOabcdefgh1234"

  test "requires the actual browser actor and both grants before repository access" do
    options = [demo_tenant_repository: {MissingRepository, nil}]

    for actor <- [
          nil,
          InstallationOperator.authority(),
          principal([]),
          principal(["tenants.write"]),
          principal(["flows.write"])
        ] do
      assert {:error, :forbidden} = DemoSamples.install(actor, @tenant, options)
    end

    actor = %{principal(["tenants.write", "flows.write"]) | assigned_tenants: %{}}
    assert {:error, :forbidden} = DemoSamples.install(actor, @tenant, options)
  end

  test "rejects an invalid tenant locator before repository access" do
    actor = principal(["tenants.write", "flows.write"])
    assert {:error, :invalid_tenant_key} = DemoSamples.install(actor, "", [])
  end

  test "ships one parseable, versioned onboarding flow" do
    entries = DemoSamples.catalog("google")

    assert Enum.map(entries, & &1.id) == ["sample-voice-conversation"]

    for entry <- entries do
      assert entry.name == "Demo AI Receptionist"
      assert entry.source.name == entry.name
      assert entry.version == 1
      assert entry.source.schema_version == Vxpipe.CallEngine.FlowDefinition.schema_version()
      assert entry.source.defaults.model_type == "llm"

      assert {:ok, flow} =
               Vxpipe.CallEngine.FlowDefinition.new(entry.source,
                 resource_id: entry.id,
                 revision: 1
               )

      assert flow.default_capabilities.model_inference.provider == "google"
      assert flow.default_capabilities.text_to_speech.model == "flux"
      assert flow.default_capabilities.text_to_speech.options == %{"voice" => "haley"}
    end

    assert Enum.all?(DemoSamples.catalog("zenmux"), fn entry ->
             {:ok, flow} =
               Vxpipe.CallEngine.FlowDefinition.new(entry.source,
                 resource_id: entry.id,
                 revision: 1
               )

             flow.default_capabilities.model_inference.provider == "zenmux"
           end)
  end

  defp principal(grants) do
    %Principal{
      user_public_id: "user",
      session_public_id: "session",
      account_kind: :member,
      grants: MapSet.new(grants),
      assigned_tenants: %{@tenant => :read_write},
      all_tenant_actions: MapSet.new()
    }
  end
end
