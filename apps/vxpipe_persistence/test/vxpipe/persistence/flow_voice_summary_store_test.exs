defmodule Vxpipe.Persistence.FlowVoiceSummaryStoreTest do
  use Vxpipe.Persistence.DataCase, async: false

  alias Vxpipe.Calls.{Administration, FlowVoiceSummaries, Flows}
  alias Vxpipe.Persistence.{FlowStore, CredentialStore, Repo}
  alias Vxpipe.Persistence.Schema.{Flow, FlowVoiceSummary}

  @tts %{
    provider: "morse_code_api",
    model: "morse_v1",
    credential_name: "default",
    options: %{voice: "morse", sample_rate: 16_000}
  }

  setup do
    options = [
      credential_repository: {CredentialStore, Repo},
      provider_credential_repository: {__MODULE__, :voice_credentials},
      flow_repository: {FlowStore, Repo},
      tenant_key_generator: fn -> Base.encode16(:crypto.strong_rand_bytes(8), case: :upper) end,
      uuid_generator: &Ecto.UUID.generate/0,
      registries: %{host_tools: %{}}
    ]

    assert {:ok, tenant, _issued} =
             Administration.bootstrap_tenant("Voice summaries", [:admin], options)

    assert {:ok, other, _} = Administration.bootstrap_tenant("Other tenant", [:admin], options)

    options =
      Keyword.put(
        options,
        :telephony_service_repository,
        Vxpipe.Calls.TestTelephonyServiceRepository.repository([tenant, other])
      )

    [tenant: tenant, other: other, options: options]
  end

  def resolve(:voice_credentials, tenant_key, "morse_code_api", "default") do
    {:ok,
     %Vxpipe.Calls.ResolvedProviderCredential{
       credential: %Vxpipe.Calls.ProviderCredential{
         id: "voice-credential",
         tenant_key: tenant_key,
         owner: {:tenant, tenant_key},
         provider: "morse_code_api",
         name: "default",
         auth_kind: "api_key"
       },
       payload: %{"api_key" => "synthetic-voice"}
     }}
  end

  def resolve(_context, _tenant, _provider, _name), do: {:error, :not_found}
  def with_active(_context, _tenant_key, _requirements, operation), do: operation.()

  test "upsert and fetch roundtrip within the owning tenant", %{tenant: tenant, options: options} do
    {:ok, draft} = Flows.save(tenant.key, voice_source(%{}), options)
    key = FlowVoiceSummaries.field_key("assistant", "text_to_speech")
    entry = entry(key, "morse", %{"id" => "morse", "name" => "Morse", "attributes" => []})

    assert :ok =
             FlowStore.upsert_voice_summary(
               Repo,
               tenant.key,
               draft.flow_id,
               draft.revision,
               entry
             )

    assert {:ok, [stored]} =
             FlowStore.fetch_voice_summaries(Repo, tenant.key, draft.flow_id)

    assert stored.field_key == key
    assert stored.provider == "morse_code_api"
    assert stored.credential_name == "default"
    assert stored.voice_id == "morse"
    assert JSON.decode!(stored.summary)["name"] == "Morse"
    assert %DateTime{} = stored.updated_at

    overwritten = %{entry | voice_id: "other", summary: JSON.encode!(%{"id" => "other"})}

    assert :ok =
             FlowStore.upsert_voice_summary(
               Repo,
               tenant.key,
               draft.flow_id,
               draft.revision,
               overwritten
             )

    assert {:ok, [again]} =
             FlowStore.fetch_voice_summaries(Repo, tenant.key, draft.flow_id)

    assert again.voice_id == "other"

    assert {:error, :not_found} =
             FlowStore.fetch_voice_summaries(Repo, tenant.key, "999999999")

    assert {:error, :not_found} =
             FlowStore.upsert_voice_summary(Repo, tenant.key, "999999999", 1, entry)
  end

  test "tenant isolation follows the flow tenant", %{
    tenant: tenant,
    other: other,
    options: options
  } do
    {:ok, draft} = Flows.save(tenant.key, voice_source(%{}), options)
    key = FlowVoiceSummaries.field_key("assistant", "text_to_speech")
    entry = entry(key, "morse", %{"id" => "morse"})

    assert {:error, :not_found} =
             FlowStore.fetch_voice_summaries(Repo, other.key, draft.flow_id)

    assert {:error, :not_found} =
             FlowStore.upsert_voice_summary(
               Repo,
               other.key,
               draft.flow_id,
               draft.revision,
               entry
             )

    assert :ok =
             FlowStore.upsert_voice_summary(
               Repo,
               tenant.key,
               draft.flow_id,
               draft.revision,
               entry
             )
  end

  test "maintain moves before pruning and survives swaps", %{tenant: tenant, options: options} do
    source = voice_source(%{"alpha" => agent(), "bravo" => agent()})
    {:ok, draft} = Flows.save(tenant.key, source, options)
    alpha = FlowVoiceSummaries.field_key("alpha", "text_to_speech")
    bravo = FlowVoiceSummaries.field_key("bravo", "text_to_speech")

    :ok =
      FlowStore.upsert_voice_summary(
        Repo,
        tenant.key,
        draft.flow_id,
        draft.revision,
        entry(alpha, "morse", %{"id" => "alpha-voice"})
      )

    :ok =
      FlowStore.upsert_voice_summary(
        Repo,
        tenant.key,
        draft.flow_id,
        draft.revision,
        entry(bravo, "morse", %{"id" => "bravo-voice"})
      )

    options = Keyword.put(options, :flow_id, draft.flow_id)

    assert {:ok, _} =
             Flows.save(
               tenant.key,
               source,
               Keyword.put(options, :participant_renames, %{
                 "alpha" => "bravo",
                 "bravo" => "alpha"
               })
             )

    assert {:ok, rows} = FlowStore.fetch_voice_summaries(Repo, tenant.key, draft.flow_id)
    by_key = Map.new(rows, &{&1.field_key, &1})
    assert JSON.decode!(by_key[alpha].summary)["id"] == "bravo-voice"
    assert JSON.decode!(by_key[bravo].summary)["id"] == "alpha-voice"

    assert {:ok, _} =
             Flows.save(
               tenant.key,
               voice_source(%{"bravo" => agent()}),
               Keyword.put(options, :participant_renames, %{"alpha" => "bravo"})
             )

    assert {:ok, [remaining]} =
             FlowStore.fetch_voice_summaries(Repo, tenant.key, draft.flow_id)

    assert remaining.field_key == bravo
    assert JSON.decode!(remaining.summary)["id"] == "bravo-voice"
  end

  test "saving through the store prunes removed fields and moves renames", %{
    tenant: tenant,
    options: options
  } do
    {:ok, draft} = Flows.save(tenant.key, voice_source(%{"helper" => agent()}), options)
    helper = FlowVoiceSummaries.field_key("helper", "text_to_speech")

    :ok =
      FlowStore.upsert_voice_summary(
        Repo,
        tenant.key,
        draft.flow_id,
        draft.revision,
        entry(helper, "morse", %{"id" => "morse"})
      )

    renamed =
      voice_source(%{"aide" => agent()})

    edit_options =
      options
      |> Keyword.put(:flow_id, draft.flow_id)
      |> Keyword.put(:participant_renames, %{"helper" => "aide"})

    assert {:ok, saved} = Flows.save(tenant.key, renamed, edit_options)
    assert saved.revision == 2

    # A lookup started before the rename may finish after revision 2 commits.
    assert :ok =
             FlowStore.upsert_voice_summary(
               Repo,
               tenant.key,
               draft.flow_id,
               1,
               entry(helper, "morse", %{"name" => "Late", "attributes" => []})
             )

    aide = FlowVoiceSummaries.field_key("aide", "text_to_speech")
    assert {:ok, rows} = FlowStore.fetch_voice_summaries(Repo, tenant.key, draft.flow_id)
    assert [%{field_key: ^aide, voice_id: "morse"}] = Enum.filter(rows, &(&1.field_key == aide))
    refute Enum.any?(rows, &(&1.field_key == helper))
  end

  test "editing participant labels preserves historical source, the human route ref and the agent voice",
       %{
         tenant: tenant,
         options: options
       } do
    source =
      voice_source(%{})
      |> Map.drop([:entry_caller, :entry_receiver])
      |> Map.update!(:participants, &Map.delete(&1, "__entry__"))
      |> Map.merge(%{
        schema_version: "20261128.01",
        incoming_call: %{caller: "caller", handled_by: "assistant"}
      })
      |> put_in([:participants, "assistant", :capabilities], %{text_to_speech: @tts})

    assert {:ok, first} = Flows.save(tenant.key, source, options)
    assert {:ok, live} = Flows.publish(tenant.key, first.flow_id, first.revision, options)
    assert [route] = live.routes
    field = FlowVoiceSummaries.field_key("assistant", "text_to_speech")

    assert :ok =
             FlowStore.upsert_voice_summary(
               Repo,
               tenant.key,
               first.flow_id,
               first.revision,
               entry(field, "morse", %{"id" => "morse"})
             )

    named =
      first.flow_definition
      |> put_in(["participants", "assistant", "name"], "Billing desk")
      |> put_in(["participants", "caller", "name"], "Customer")

    assert {:ok, draft} =
             Flows.save(tenant.key, named, Keyword.put(options, :flow_id, first.flow_id))

    assert draft.publication.unpublished_changes
    assert {:ok, old} = Flows.fetch(tenant.key, first.flow_id, first.revision, options)
    assert old.flow_definition == first.flow_definition
    assert old.source_digest == first.source_digest
    assert {:ok, current} = Flows.resolve_route(tenant.key, route.key, options)
    assert current.flow_revision == first.revision

    assert {:ok, published} = Flows.publish(tenant.key, draft.flow_id, draft.revision, options)
    assert published.flow_definition == named
    assert [next_route] = published.routes
    assert published.publication.version == live.publication.version + 1
    assert route.participant_ref == "caller"
    assert next_route.participant_ref == route.participant_ref
    assert {:error, :route_unavailable} = Flows.resolve_route(tenant.key, route.key, options)
    assert {:ok, active} = Flows.resolve_route(tenant.key, next_route.key, options)
    assert active.flow_revision == draft.revision
    refute next_route.key == route.key

    assert {:ok, [%{field_key: ^field, voice_id: "morse"}]} =
             FlowStore.fetch_voice_summaries(Repo, tenant.key, first.flow_id)
  end

  test "a failed summary move rolls back the new revision", %{tenant: tenant, options: options} do
    {:ok, draft} = Flows.save(tenant.key, voice_source(%{"helper" => agent()}), options)
    key = FlowVoiceSummaries.field_key("helper", "text_to_speech")

    assert :ok =
             FlowStore.upsert_voice_summary(
               Repo,
               tenant.key,
               draft.flow_id,
               1,
               entry(key, "morse", %{"name" => "Morse", "attributes" => []})
             )

    Repo.query!(
      "ALTER TABLE flow_voice_summaries ADD CHECK (field_key <> '[\"aide\",\"text_to_speech\"]')"
    )

    update =
      Keyword.merge(options,
        flow_id: draft.flow_id,
        participant_renames: %{"helper" => "aide"}
      )

    assert {:error, _} = Flows.save(tenant.key, voice_source(%{"aide" => agent()}), update)
    assert {:ok, 2} = FlowStore.next_revision(Repo, tenant.key, draft.flow_id)

    assert {:ok, [%{field_key: ^key}]} =
             FlowStore.fetch_voice_summaries(Repo, tenant.key, draft.flow_id)
  end

  test "deleting the flow cascades its summaries", %{tenant: tenant, options: options} do
    {:ok, draft} = Flows.save(tenant.key, voice_source(%{}), options)
    key = FlowVoiceSummaries.field_key("assistant", "text_to_speech")

    :ok =
      FlowStore.upsert_voice_summary(
        Repo,
        tenant.key,
        draft.flow_id,
        draft.revision,
        entry(key, "morse", %{"id" => "morse"})
      )

    assert Repo.aggregate(FlowVoiceSummary, :count) == 1

    spec = Repo.get_by!(Flow, id: String.to_integer(draft.flow_id))
    Repo.delete!(spec)

    assert Repo.aggregate(FlowVoiceSummary, :count) == 0
  end

  defp entry(field_key, voice_id, voice) do
    %{
      field_key: field_key,
      provider: "morse_code_api",
      credential_name: "default",
      voice_id: voice_id,
      summary: JSON.encode!(voice),
      updated_at: DateTime.utc_now()
    }
  end

  defp voice_source(extra_participants) do
    %{
      schema_version: "20261128.01",
      name: "Voice summaries",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "test"},
          text_to_speech: @tts
        }
      },
      participants:
        Map.merge(
          %{
            "__entry__" => %{type: "entry", opening: %{type: "text", text: "Welcome."}},
            "caller" => %{
              type: "human",
              connection: %{service: "web", mode: "receive", admission: "start_call"}
            },
            "assistant" => agent()
          },
          extra_participants
        )
    }
  end

  defp agent do
    %{
      type: "agent",
      prompt: "Help the caller.",
      first_message: %{mode: "wait_for_input"},
      tools: %{},
      transfers: []
    }
  end
end
