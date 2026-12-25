defmodule Vxpipe.Calls.FlowPreviewTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Calls.{Administration, Flows, FlowPreview, TestMemoryRepository}
  alias Vxpipe.Identity.Principal

  setup do
    store = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(store),
      flow_repository: TestMemoryRepository.flow_repository(store),
      registries: %{host_tools: %{}}
    ]

    {:ok, tenant, _} = Administration.bootstrap_tenant("Preview", [:admin], options)
    assigned = %{tenant.key => :read_write}

    actor = %Principal{
      user_public_id: Vxpipe.Calls.PublicId.uuid(),
      session_public_id: nil,
      credential_kind: :oauth,
      oauth_grant_public_id: Vxpipe.Calls.PublicId.uuid(),
      account_kind: :admin,
      grants: MapSet.new(~w(flows.read calls.read calls.write diagnostics.read)),
      assigned_tenants: assigned,
      delegation: %{assigned_tenants: assigned, all_tenant_actions: MapSet.new()}
    }

    source = %{
      schema_version: Vxpipe.CallEngine.FlowDefinition.schema_version(),
      incoming_call: %{caller: "caller", handled_by: "agent"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "test"},
          text_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "agent" => %{type: "agent", prompt: "Help the caller.", transfers: ["staff"]},
        "staff" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "transfer"},
          transfer_notice: "Private briefing"
        }
      }
    }

    {:ok, saved} = Flows.save(tenant.key, source, options)
    %{actor: actor, tenant: tenant.key, id: saved.flow_id, options: options, flow_definition: source}
  end

  test "isolates a saved revision without publishing or allocating normal admission", ctx do
    assert {:ok, preview} = FlowPreview.prepare(ctx.actor, ctx.tenant, ctx.id, 1, ctx.options)
    assert preview.plan.diagnostic
    assert preview.plan.flow_revision == 1
    assert preview.plan.max_duration_ms <= 180_000
    refute preview.plan.media_policy.record_audio
    assert preview.plan.participants["staff"].connection.service == :web

    assert {:ok, %{published_revision: nil, latest_revision: 1}} =
             Vxpipe.Calls.fetch_operator_flow(ctx.actor, ctx.tenant, ctx.id, ctx.options)

    assert {:ok, _} =
             Flows.save(ctx.tenant, ctx.flow_definition, Keyword.put(ctx.options, :flow_id, ctx.id))

    assert {:error, :stale_revision} =
             FlowPreview.prepare(ctx.actor, ctx.tenant, ctx.id, 1, ctx.options)
  end

  test "each grant and the delegated tenant are required", ctx do
    for actor <- [
          %{ctx.actor | delegation: nil},
          %{ctx.actor | oauth_grant_public_id: "invalid"},
          %{ctx.actor | delegation: %{assigned_tenants: %{}, all_tenant_actions: MapSet.new()}}
        ] do
      assert {:error, :probe_denied} =
               FlowPreview.prepare(actor, ctx.tenant, ctx.id, 1, ctx.options)
    end

    for grant <- ctx.actor.grants do
      actor = %{ctx.actor | grants: MapSet.delete(ctx.actor.grants, grant)}

      assert {:error, :probe_denied} =
               FlowPreview.prepare(actor, ctx.tenant, ctx.id, 1, ctx.options)
    end

    assert {:error, :probe_denied} =
             FlowPreview.prepare(ctx.actor, "ZZZZZZZZZZZZZZZZ", ctx.id, 1, ctx.options)
  end

  test "replaces both telephone legs without touching the stored route", ctx do
    repository = Vxpipe.Calls.TestTelephonyServiceRepository.repository([%{key: ctx.tenant}])

    options =
      Keyword.merge(ctx.options,
        telephony_service_repository: repository,
        number_reader: fn _, %{search: n} -> {:ok, %{numbers: [%{number: n}], next_page: nil}} end
      )

    change =
      ctx.flow_definition
      |> put_in([:participants, "caller", :connection], %{
        service: "primary-phone",
        mode: "receive",
        admission: "start_call",
        number: "+15550001000"
      })
      |> put_in([:participants, "staff", :connection], %{
        service: "primary-phone",
        mode: "dial",
        admission: "transfer",
        number: "+15550001001",
        caller_id: %{type: "incoming_number"}
      })

    assert {:ok, stored} = Flows.save(ctx.tenant, change, options)

    assert {:ok, preview} =
             FlowPreview.prepare(ctx.actor, ctx.tenant, stored.flow_id, 1, ctx.options)

    assert preview.substitutions == ["caller", "staff"]
    assert preview.plan.participants["caller"].connection.service == :web
    assert preview.plan.participants["staff"].connection.service == :web
    assert {:ok, original} = Flows.fetch(ctx.tenant, stored.flow_id, 1, options)
    assert original.flow_definition == stored.flow_definition

    assert {:error, :route_unavailable} =
             Flows.resolve_telephony_route(
               {:tenant, ctx.tenant},
               "primary-phone",
               "+15550001000",
               options
             )
  end

  test "rejects remote media before any preparation", ctx do
    change =
      Map.put(ctx.flow_definition, :wait_sounds, %{transfer_to_human: "https://example.org/unapproved.wav"})

    assert {:ok, _} = Flows.save(ctx.tenant, change, Keyword.put(ctx.options, :flow_id, ctx.id))

    assert {:error, :unapproved_effect} =
             FlowPreview.prepare(ctx.actor, ctx.tenant, ctx.id, 2, ctx.options)
  end
end
