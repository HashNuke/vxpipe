defmodule Vxpipe.Persistence.VoiceCatalogCacheTest do
  use Vxpipe.Persistence.DataCase, async: false
  alias Vxpipe.Persistence.{VoiceCatalogWorker, ProviderCatalogStore, Repo}
  alias Vxpipe.Persistence.Schema.{Tenant, ProviderCredential}
  alias Vxpipe.Calls.CachedVoices
  @repository {ProviderCatalogStore, Repo}
  @scope %{provider: "rime", model: "coda", capability: "text_to_speech"}
  @key "voices:public:rime"

  test "miss serves one page, stale returns saved data and manual refresh has a cooldown" do
    queue = fn key ->
      send(self(), {:queued, key})
      :ok
    end

    fallback = fn _, _ -> {:ok, %{voices: [], nextCursor: "live"}} end

    read = fn op ->
      CachedVoices.request(@repository, @scope, @key, :public, op, %{}, queue, fallback)
    end

    assert {:ok, %{nextCursor: "live"}} = read.(:list)
    assert_received {:queued, @key}
    value = ~s([{"id":"astra","name":"Astra","attributes":[]}])

    :ok =
      ProviderCatalogStore.put(Repo, @key, 1, value, DateTime.add(DateTime.utc_now(), -90_000))

    assert {:ok, %{name: "Astra"}} = read.({:get, "astra"})
    assert_received {:queued, @key}
    :ok = ProviderCatalogStore.put(Repo, @key, 1, value, DateTime.utc_now())
    # A client holding a live cursor must finish that listing on its original source.
    assert {:ok, %{nextCursor: "live"}} =
             CachedVoices.request(
               @repository,
               @scope,
               @key,
               :public,
               :list,
               %{"cursor" => "provider-token"},
               queue,
               fallback
             )

    assert {:ok, %{status: "fresh"}} = read.(:refresh)
    refute_received {:queued, _}
  end

  test "a cold saved-voice lookup finds an Inworld voice on the second live page" do
    scope = %{provider: "inworld", model: "inworld-tts-2", capability: "text_to_speech"}
    id = Ecto.UUID.generate()

    plug = fn conn ->
      case Plug.Conn.fetch_query_params(conn).query_params["pageToken"] do
        nil ->
          Req.Test.json(conn, %{voices: [], nextPageToken: "more"})

        "more" ->
          Req.Test.json(conn, %{voices: [%{voiceId: "saved", displayName: "Saved Voice"}]})
      end
    end

    live = fn
      {:get, voice_id}, _ ->
        Vxpipe.Providers.Inworld.Voices.get(scope, voice_id, %{"api_key" => "fixture"},
          plug: plug
        )

      :list, _ ->
        Vxpipe.Providers.Inworld.Voices.list(
          scope,
          %{cursor: nil, search: "", filters: %{}},
          %{"api_key" => "fixture"},
          plug: plug
        )
    end

    assert {:ok, %{id: "saved", name: "Saved Voice"}} =
             CachedVoices.request(
               @repository,
               scope,
               "voices:cred:" <> id,
               {"tenant", id, 1},
               {:get, "saved"},
               %{},
               fn _ -> :ok end,
               live
             )
  end

  test "derived country choices come from the cached voices and validate the query" do
    value =
      ~s([{"id":"astra","name":"Astra","attributes":[{"key":"country","label":"Country","value":"Canada"}]}])

    :ok = ProviderCatalogStore.put(Repo, @key, 1, value, DateTime.utc_now())

    request = fn op, query ->
      CachedVoices.request(@repository, @scope, @key, :public, op, query, fn _ -> :ok end, fn _,
                                                                                              _ ->
        flunk("unexpected live request")
      end)
    end

    assert {:ok, description} = request.(:describe, %{})

    assert %{type: "select", options: [%{value: "Canada"}]} =
             Enum.find(description.filters, &(&1.key == "country"))

    assert {:ok, %{voices: [%{id: "astra"}]}} =
             request.(:list, %{"filters" => %{"country" => "Canada"}})

    assert {:error, :invalid_voice_query} =
             request.(:list, %{"filters" => %{"country" => "unknown"}})
  end

  test "bounded account catalogs use credential keys and unmeasured Cartesia stays live" do
    for provider <- ~w(inworld mistral soniox minimax elevenlabs),
        do:
          assert(
            Vxpipe.CallEngine.VoiceCatalog.Snapshot.policy(provider) == {:cached, :credential}
          )

    assert Vxpipe.CallEngine.VoiceCatalog.Snapshot.policy("cartesia") == :live
  end

  test "rotation during sync cannot publish old results and rejection invalidates only the fetched version" do
    tenant = Repo.insert!(%Tenant{name: "Tenant", key: "1234567890123456"})

    cred =
      Repo.insert!(%ProviderCredential{
        public_id: Ecto.UUID.generate(),
        tenant_id: tenant.id,
        provider: "elevenlabs",
        name: "voices",
        auth_kind: "api_key",
        encrypted_payload: <<0::256>>,
        encryption_key_id: "catalog",
        payload_schema_version: 1,
        version: 1,
        status: "active"
      })

    key = "voices:cred:" <> cred.public_id
    scope = {tenant.key, cred.public_id, 1}
    assert :ok = ProviderCatalogStore.put(Repo, key, 1, "[]", DateTime.utc_now(), scope)
    sync = fn fun -> VoiceCatalogWorker.sync(Repo, key, scope, fun) end
    assert {:snooze, seconds} = sync.(fn -> {:error, :voice_catalog_rate_limited} end)
    assert seconds > 0
    assert {:error, _} = sync.(fn -> {:error, :voice_catalog_unavailable} end)
    assert {:ok, %{value: "[]"}} = ProviderCatalogStore.fetch(Repo, key, 1, scope)
    assert :ok = sync.(fn -> {:error, :voice_catalog_credentials_rejected} end)
    assert :miss = ProviderCatalogStore.fetch(Repo, key, 1, scope)

    sync.(fn ->
      Repo.update!(Ecto.Changeset.change(cred, version: 2))
      {:ok, []}
    end)

    assert :miss = ProviderCatalogStore.fetch(Repo, key, 1, {tenant.key, cred.public_id, 2})
  end
end
