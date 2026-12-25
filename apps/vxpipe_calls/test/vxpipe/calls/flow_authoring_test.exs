defmodule Vxpipe.Calls.FlowAuthoringTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Calls.{FlowAuthoring, InstallationOperator, Principal}

  test "rejects missing authority, tenant substitution and calls-only keys before spec processing" do
    author = %Principal{
      tenant_key: "AAAAAAAAAAAAAAAA",
      api_key_id: "key",
      scopes: MapSet.new([:admin])
    }

    calls = %{author | scopes: MapSet.new([:calls])}

    for {principal, tenant, reason} <- [
          {nil, author.tenant_key, :authoring_authority_required},
          {%InstallationOperator{grant: :invalid}, author.tenant_key,
           :authoring_authority_required},
          {author, "BBBBBBBBBBBBBBBB", :tenant_access_forbidden},
          {calls, author.tenant_key, :insufficient_scope}
        ] do
      assert {:error, ^reason} = FlowAuthoring.save(principal, tenant, %{}, [])
      assert {:error, ^reason} = FlowAuthoring.publish(principal, tenant, "spec", 1, [])
    end
  end

  test "authors may append to existing IDs but cannot allocate a chosen ID" do
    alias Vxpipe.Calls.{Administration, Flows, TestMemoryRepository}
    repository = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: {TestMemoryRepository, repository},
      flow_repository: {TestMemoryRepository, repository},
      registries: %{host_tools: %{}}
    ]

    {:ok, tenant, _} = Administration.bootstrap_tenant("Authoring IDs", [:admin], options)
    {:ok, other, _} = Administration.bootstrap_tenant("Other tenant", [:admin], options)

    source = %{
      "schema_version" => "20261128.01",
      "incoming_call" => %{"caller" => "caller", "handled_by" => "assistant"},
      "defaults" => %{
        "model_type" => "llm",
        "capabilities" => %{
          "model_inference" => %{"provider" => "fixture", "model" => "test"},
          "text_to_speech" => %{"provider" => "morse", "model" => "morse"},
          "speech_to_text" => %{"provider" => "morse", "model" => "morse"}
        }
      },
      "participants" => %{
        "caller" => %{
          "type" => "human",
          "connection" => %{"service" => "web", "mode" => "receive", "admission" => "start_call"}
        },
        "assistant" => %{"type" => "agent", "prompt" => "Help."}
      }
    }

    principal = %Principal{
      tenant_key: tenant.key,
      api_key_id: "key",
      scopes: MapSet.new([:admin])
    }

    {:ok, foreign} = Flows.save(other.key, source, options)

    for authority <- [principal, InstallationOperator.authority()] do
      for id <- ["new", "11111111-1111-4111-8111-111111111111", foreign.flow_id] do
        assert {:error, :not_found} =
                 FlowAuthoring.save(
                   authority,
                   tenant.key,
                   source,
                   Keyword.put(options, :flow_id, id)
                 )

        assert {:error, :not_found} = Flows.fetch(tenant.key, id, 1, options)
      end

      assert {:ok, first} = FlowAuthoring.save(authority, tenant.key, source, options)

      assert first.flow_id =~
               ~r/\A[1-9][0-9]*\z/

      assert {:ok, second} =
               FlowAuthoring.save(
                 authority,
                 tenant.key,
                 Map.put(source, "name", "Changed"),
                 Keyword.put(options, :flow_id, first.flow_id)
               )

      assert second.flow_id == first.flow_id
      assert second.revision == 2
      assert {:ok, original} = Flows.fetch(tenant.key, first.flow_id, 1, options)
      assert original.flow_definition == source
    end
  end
end
