defmodule Vxpipe.Persistence.CallSpecVoiceSummaryStoreTest do
  use Vxpipe.Persistence.DataCase, async: false

  alias Vxpipe.Calls.{Administration, CallSpecVoiceSummaries, CallSpecs}
  alias Vxpipe.Persistence.{CallSpecStore, CredentialStore, Repo}
  alias Vxpipe.Persistence.Schema.{CallSpec, CallSpecVoiceSummary}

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
      call_spec_repository: {CallSpecStore, Repo},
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
    {:ok, draft} = CallSpecs.save(tenant.key, voice_source(%{}), options)
    key = CallSpecVoiceSummaries.field_key("assistant", "text_to_speech")
    entry = entry(key, "morse", %{"id" => "morse", "name" => "Morse", "attributes" => []})

    assert :ok =
             CallSpecStore.upsert_voice_summary(
               Repo,
               tenant.key,
               draft.call_spec_id,
               draft.revision,
               entry
             )

    assert {:ok, [stored]} =
             CallSpecStore.fetch_voice_summaries(Repo, tenant.key, draft.call_spec_id)

    assert stored.field_key == key
    assert stored.provider == "morse_code_api"
    assert stored.credential_name == "default"
    assert stored.voice_id == "morse"
    assert JSON.decode!(stored.summary)["name"] == "Morse"
    assert %DateTime{} = stored.updated_at

    overwritten = %{entry | voice_id: "other", summary: JSON.encode!(%{"id" => "other"})}

    assert :ok =
             CallSpecStore.upsert_voice_summary(
               Repo,
               tenant.key,
               draft.call_spec_id,
               draft.revision,
               overwritten
             )

    assert {:ok, [again]} =
             CallSpecStore.fetch_voice_summaries(Repo, tenant.key, draft.call_spec_id)

    assert again.voice_id == "other"

    assert {:error, :not_found} =
             CallSpecStore.fetch_voice_summaries(Repo, tenant.key, "999999999")

    assert {:error, :not_found} =
             CallSpecStore.upsert_voice_summary(Repo, tenant.key, "999999999", 1, entry)
  end

  test "tenant isolation follows the call spec tenant", %{
    tenant: tenant,
    other: other,
    options: options
  } do
    {:ok, draft} = CallSpecs.save(tenant.key, voice_source(%{}), options)
    key = CallSpecVoiceSummaries.field_key("assistant", "text_to_speech")
    entry = entry(key, "morse", %{"id" => "morse"})

    assert {:error, :not_found} =
             CallSpecStore.fetch_voice_summaries(Repo, other.key, draft.call_spec_id)

    assert {:error, :not_found} =
             CallSpecStore.upsert_voice_summary(
               Repo,
               other.key,
               draft.call_spec_id,
               draft.revision,
               entry
             )

    assert :ok =
             CallSpecStore.upsert_voice_summary(
               Repo,
               tenant.key,
               draft.call_spec_id,
               draft.revision,
               entry
             )
  end

  test "maintain moves before pruning and survives swaps", %{tenant: tenant, options: options} do
    source = voice_source(%{"alpha" => agent(), "bravo" => agent()})
    {:ok, draft} = CallSpecs.save(tenant.key, source, options)
    alpha = CallSpecVoiceSummaries.field_key("alpha", "text_to_speech")
    bravo = CallSpecVoiceSummaries.field_key("bravo", "text_to_speech")

    :ok =
      CallSpecStore.upsert_voice_summary(
        Repo,
        tenant.key,
        draft.call_spec_id,
        draft.revision,
        entry(alpha, "morse", %{"id" => "alpha-voice"})
      )

    :ok =
      CallSpecStore.upsert_voice_summary(
        Repo,
        tenant.key,
        draft.call_spec_id,
        draft.revision,
        entry(bravo, "morse", %{"id" => "bravo-voice"})
      )

    options = Keyword.put(options, :call_spec_id, draft.call_spec_id)

    assert {:ok, _} =
             CallSpecs.save(
               tenant.key,
               source,
               Keyword.put(options, :participant_renames, %{
                 "alpha" => "bravo",
                 "bravo" => "alpha"
               })
             )

    assert {:ok, rows} = CallSpecStore.fetch_voice_summaries(Repo, tenant.key, draft.call_spec_id)
    by_key = Map.new(rows, &{&1.field_key, &1})
    assert JSON.decode!(by_key[alpha].summary)["id"] == "bravo-voice"
    assert JSON.decode!(by_key[bravo].summary)["id"] == "alpha-voice"

    assert {:ok, _} =
             CallSpecs.save(
               tenant.key,
               voice_source(%{"bravo" => agent()}),
               Keyword.put(options, :participant_renames, %{"alpha" => "bravo"})
             )

    assert {:ok, [remaining]} =
             CallSpecStore.fetch_voice_summaries(Repo, tenant.key, draft.call_spec_id)

    assert remaining.field_key == bravo
    assert JSON.decode!(remaining.summary)["id"] == "bravo-voice"
  end

  test "saving through the store prunes removed fields and moves renames", %{
    tenant: tenant,
    options: options
  } do
    {:ok, draft} = CallSpecs.save(tenant.key, voice_source(%{"helper" => agent()}), options)
    helper = CallSpecVoiceSummaries.field_key("helper", "text_to_speech")

    :ok =
      CallSpecStore.upsert_voice_summary(
        Repo,
        tenant.key,
        draft.call_spec_id,
        draft.revision,
        entry(helper, "morse", %{"id" => "morse"})
      )

    renamed =
      voice_source(%{"aide" => agent()})
      |> Map.put(:entry_receiver, "assistant")

    edit_options =
      options
      |> Keyword.put(:call_spec_id, draft.call_spec_id)
      |> Keyword.put(:participant_renames, %{"helper" => "aide"})

    assert {:ok, saved} = CallSpecs.save(tenant.key, renamed, edit_options)
    assert saved.revision == 2

    # A lookup started before the rename may finish after revision 2 commits.
    assert :ok =
             CallSpecStore.upsert_voice_summary(
               Repo,
               tenant.key,
               draft.call_spec_id,
               1,
               entry(helper, "morse", %{"name" => "Late", "attributes" => []})
             )

    aide = CallSpecVoiceSummaries.field_key("aide", "text_to_speech")
    assert {:ok, rows} = CallSpecStore.fetch_voice_summaries(Repo, tenant.key, draft.call_spec_id)
    assert [%{field_key: ^aide, voice_id: "morse"}] = Enum.filter(rows, &(&1.field_key == aide))
    refute Enum.any?(rows, &(&1.field_key == helper))
  end

  test "a failed summary move rolls back the new revision", %{tenant: tenant, options: options} do
    {:ok, draft} = CallSpecs.save(tenant.key, voice_source(%{"helper" => agent()}), options)
    key = CallSpecVoiceSummaries.field_key("helper", "text_to_speech")

    assert :ok =
             CallSpecStore.upsert_voice_summary(
               Repo,
               tenant.key,
               draft.call_spec_id,
               1,
               entry(key, "morse", %{"name" => "Morse", "attributes" => []})
             )

    Repo.query!(
      "ALTER TABLE call_spec_voice_summaries ADD CHECK (field_key <> '[\"aide\",\"text_to_speech\"]')"
    )

    update =
      Keyword.merge(options,
        call_spec_id: draft.call_spec_id,
        participant_renames: %{"helper" => "aide"}
      )

    assert {:error, _} = CallSpecs.save(tenant.key, voice_source(%{"aide" => agent()}), update)
    assert {:ok, 2} = CallSpecStore.next_revision(Repo, tenant.key, draft.call_spec_id)

    assert {:ok, [%{field_key: ^key}]} =
             CallSpecStore.fetch_voice_summaries(Repo, tenant.key, draft.call_spec_id)
  end

  test "deleting the call spec cascades its summaries", %{tenant: tenant, options: options} do
    {:ok, draft} = CallSpecs.save(tenant.key, voice_source(%{}), options)
    key = CallSpecVoiceSummaries.field_key("assistant", "text_to_speech")

    :ok =
      CallSpecStore.upsert_voice_summary(
        Repo,
        tenant.key,
        draft.call_spec_id,
        draft.revision,
        entry(key, "morse", %{"id" => "morse"})
      )

    assert Repo.aggregate(CallSpecVoiceSummary, :count) == 1

    spec = Repo.get_by!(CallSpec, id: String.to_integer(draft.call_spec_id))
    Repo.delete!(spec)

    assert Repo.aggregate(CallSpecVoiceSummary, :count) == 0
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
      schema_version: "20260915.01",
      name: "Voice summaries",
      entry_caller: "caller",
      entry_receiver: "assistant",
      defaults: %{
        capabilities: %{
          model_inference: %{provider: "fixture", model: "test"},
          text_to_speech: @tts
        }
      },
      opening_audio: %{type: "text", text: "Welcome.", text_to_speech: @tts},
      participants:
        Map.merge(
          %{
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
