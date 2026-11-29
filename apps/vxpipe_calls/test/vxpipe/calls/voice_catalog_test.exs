defmodule Vxpipe.Calls.VoiceCatalogTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{
    InstallationOperator,
    Principal,
    ProviderCredential,
    ResolvedProviderCredential,
    VoiceCatalog
  }

  alias Vxpipe.Identity.Principal, as: UserPrincipal

  @tenant "AAAAAAAAAAAAAAAA"
  @other "BBBBBBBBBBBBBBBB"
  @scope %{
    provider: "morse_code_api",
    model: "morse_v1",
    capability: "text_to_speech",
    credential_name: "speech"
  }

  test "MiniMax voice lookups reauthorize the effective named account after reconnect" do
    scope = %{@scope | provider: "minimax", model: "speech-2.8-turbo"}

    for key <- ["fixture-before", "fixture-after"] do
      resolved = credential(@tenant)

      resolved = %{
        resolved
        | credential: %{resolved.credential | provider: "minimax"},
          payload: %{"api_key" => key}
      }

      Req.Test.stub(__MODULE__, fn conn ->
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer " <> key]

        Req.Test.json(conn, %{
          base_resp: %{status_code: 0},
          voice_cloning: [%{voice_id: "private voice"}]
        })
      end)

      opts = Keyword.put(options(resolved), :plug, {Req.Test, __MODULE__})

      assert {:ok, %{id: "private voice"}} =
               VoiceCatalog.request(actor(), @tenant, scope, {:get, "private voice"}, %{}, opts)

      assert {:error, :forbidden} = VoiceCatalog.request(actor(), @other, scope, :list, %{}, opts)

      assert {:error, :provider_credential_unavailable} =
               VoiceCatalog.request(actor(), @tenant, scope, :list, %{}, options(:missing))
    end
  end

  test "AssemblyAI language defaults and exact custom IDs require the selected binding" do
    scope = %{@scope | provider: "assemblyai", model: "assemblyai-tts-1"}
    binding = credential(@tenant)
    opts = options(%{binding | credential: %{binding.credential | provider: "assemblyai"}})

    assert {:ok, %{voices: [%{id: "aai-giada"}]}} =
             VoiceCatalog.request(
               actor(),
               @tenant,
               scope,
               :list,
               %{"filters" => %{"language" => "Italian"}},
               opts
             )

    assert_received {:resolved, @tenant, "assemblyai", "speech"}

    assert {:ok, %{id: "private-Voice"}} =
             VoiceCatalog.request(actor(), @tenant, scope, {:get, "private-Voice"}, %{}, opts)

    assert {:error, :forbidden} =
             VoiceCatalog.request(actor(), @other, scope, {:get, "private-Voice"}, %{}, opts)
  end

  test "Soniox shared voices require read access to the selected tenant and binding" do
    scope = %{@scope | provider: "soniox", model: "tts-rt-v2"}
    saved = credential(@tenant)

    saved = %{
      saved
      | credential: %{saved.credential | provider: "soniox"},
        payload: %{"api_key" => "synthetic", "region" => "jp"}
    }

    opts = options(saved) ++ [plug: {Req.Test, __MODULE__}]

    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.host == "api.jp.soniox.com"
      Req.Test.json(conn, %{voices: [%{id: "Adrian"}], next_page_cursor: nil})
    end)

    assert {:error, :forbidden} = VoiceCatalog.request(actor(), @other, scope, :list, %{}, opts)
    refute_received {:resolved, _, _, _}

    assert {:ok, %{voices: [%{id: "Adrian"}]}} =
             VoiceCatalog.request(actor(), @tenant, scope, :list, %{}, opts)

    assert_received {:resolved, @tenant, "soniox", "speech"}
  end

  test "authorizes tenant readers without granting credential management and preserves the selected binding" do
    assert {:ok, %{voices: [%{id: "morse"}]}} = request(actor(), @tenant, credential(@tenant))
    assert_received {:resolved, @tenant, "morse_code_api", "speech"}

    assert {:ok, %{providerName: "MorseCode API"}} =
             VoiceCatalog.request(
               actor(),
               @tenant,
               @scope,
               :describe,
               %{},
               options(credential(@tenant))
             )
  end

  test "the Sarvam preview proxy resolves the selected tenant binding on every play" do
    scope = %{@scope | provider: "sarvam", model: "bulbul:v4-flash"}
    resolved = credential(@tenant)
    resolved = %{resolved | credential: %{resolved.credential | provider: "sarvam"}}

    plug = fn conn ->
      assert conn.request_path == "/text-to-speech"
      assert conn.method == "POST"
      assert Plug.Conn.get_req_header(conn, "api-subscription-key") == ["private-test-key"]
      Req.Test.json(conn, %{audios: [Base.encode64("fixture")]})
    end

    opts = Keyword.put(options(resolved), :plug, plug)

    assert {:error, :forbidden} =
             VoiceCatalog.request(
               actor(),
               @other,
               scope,
               {:preview, "simran_en_customer"},
               %{},
               opts
             )

    refute_received {:resolved, _, _, _}

    assert {:ok, "fixture"} =
             VoiceCatalog.request(
               actor(),
               @tenant,
               scope,
               {:preview, "simran_en_customer"},
               %{},
               opts
             )

    assert_received {:resolved, @tenant, "sarvam", "speech"}

    assert {:error, :provider_credential_unavailable} =
             VoiceCatalog.request(
               actor(),
               @tenant,
               scope,
               {:preview, "simran_en_customer"},
               %{},
               options(:missing)
             )
  end

  test "the Inworld preview proxy resolves the selected tenant binding on every play" do
    scope = %{@scope | provider: "inworld", model: "inworld-tts-2"}
    resolved = credential(@tenant)
    resolved = %{resolved | credential: %{resolved.credential | provider: "inworld"}}

    plug = fn conn ->
      assert conn.request_path == "/tts/v1/voice:preview"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Basic private-test-key"]
      Req.Test.json(conn, %{audioContent: Base.encode64("fixture")})
    end

    opts = Keyword.put(options(resolved), :plug, plug)

    assert {:error, :forbidden} =
             VoiceCatalog.request(actor(), @other, scope, {:preview, "Ashley"}, %{}, opts)

    refute_received {:resolved, _, _, _}

    assert {:ok, "fixture"} =
             VoiceCatalog.request(actor(), @tenant, scope, {:preview, "Ashley"}, %{}, opts)

    assert_received {:resolved, @tenant, "inworld", "speech"}

    assert {:error, :provider_credential_unavailable} =
             VoiceCatalog.request(
               actor(),
               @tenant,
               scope,
               {:preview, "Ashley"},
               %{},
               options(:missing)
             )
  end

  test "denies other tenants, missing grants and narrowed delegation before credential lookup" do
    delegated = %{
      actor()
      | delegation: %{assigned_tenants: %{}, all_tenant_actions: MapSet.new()}
    }

    for {actor, tenant} <- [
          {actor(), @other},
          {%{actor() | grants: MapSet.new()}, @tenant},
          {delegated, @tenant}
        ] do
      assert {:error, :forbidden} = request(actor, tenant, credential(tenant))
      refute_received {:resolved, _, _, _}
    end
  end

  test "platform credentials require platform authoring permission; tenant API keys cannot inherit" do
    assert {:error, :provider_service_forbidden} =
             request(actor(), @tenant, credential(:platform))

    assert {:ok, _} = request(actor(["platform_services.read"]), @tenant, credential(:platform))
    assert {:ok, _} = request(InstallationOperator.authority(), @tenant, credential(:platform))
    key = %Principal{api_key_id: "key", tenant_key: @tenant, scopes: MapSet.new([:admin])}
    assert {:error, :provider_service_forbidden} = request(key, @tenant, credential(:platform))
  end

  test "checks each resolved credential for owner, status, provider and binding identity" do
    for value <- [
          credential(@other),
          %{
            credential(@tenant)
            | credential: %{credential(@tenant).credential | status: :revoked}
          },
          %{
            credential(@tenant)
            | credential: %{credential(@tenant).credential | name: "another"}
          },
          %{credential(@tenant) | payload: %{}}
        ] do
      assert {:error, :provider_credential_unavailable} = request(actor(), @tenant, value)
    end

    assert {:error, :provider_credential_unavailable} = request(actor(), @tenant, :missing)
  end

  test "re-resolves the connection after revocation rather than returning a previous catalog" do
    assert {:ok, _} = request(actor(), @tenant, credential(@tenant))
    assert {:error, :provider_credential_unavailable} = request(actor(), @tenant, :missing)
    assert_received {:resolved, @tenant, _, _}
    assert_received {:resolved, @tenant, _, _}
  end

  test "rejects invalid scope and query without leaking repository failures" do
    assert {:error, :invalid_voice_scope} =
             VoiceCatalog.request(
               actor(),
               @tenant,
               %{@scope | model: "unknown"},
               :describe,
               %{},
               options(credential(@tenant))
             )

    refute_received {:resolved, _, _, _}

    assert {:error, :invalid_voice_query} =
             VoiceCatalog.request(
               actor(),
               @tenant,
               @scope,
               :list,
               %{"search" => []},
               options(credential(@tenant))
             )

    assert {:error, :voice_catalog_unavailable} = request(actor(), @tenant, :crash)
  end

  test "Mistral preset lookups authorize the tenant and its named binding before vendor access" do
    scope = %{@scope | provider: "mistral", model: "voxtral-mini-tts-3-0"}
    resolved = credential(@tenant)
    resolved = %{resolved | credential: %{resolved.credential | provider: "mistral"}}

    assert {:ok, %{providerName: "Mistral"}} =
             VoiceCatalog.request(actor(), @tenant, scope, :describe, %{}, options(resolved))

    assert_received {:resolved, @tenant, "mistral", "speech"}

    assert {:error, :forbidden} =
             VoiceCatalog.request(actor(), @other, scope, :list, %{}, options(resolved))

    refute_received {:resolved, _, _, _}
  end

  test "Fish workspace inventory uses the selected tenant binding and denies cross-tenant access" do
    scope = %{@scope | provider: "fish_audio", model: "s2.1-pro"}
    binding = credential(@tenant)
    result = %{binding | credential: %{binding.credential | provider: "fish_audio"}}
    options = options(result) ++ [plug: {Req.Test, __MODULE__}]

    Req.Test.stub(__MODULE__, fn conn ->
      assert Plug.Conn.fetch_query_params(conn).params["self"] == "true"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer private-test-key"]
      Req.Test.json(conn, %{total: 0, items: []})
    end)

    query = %{"filters" => %{"self" => true}}

    assert {:error, :forbidden} =
             VoiceCatalog.request(actor(), @other, scope, :list, query, options)

    refute_received {:resolved, _, _, _}

    assert {:ok, %{voices: [], nextCursor: nil}} =
             VoiceCatalog.request(actor(), @tenant, scope, :list, query, options)

    assert_received {:resolved, @tenant, "fish_audio", "speech"}
  end

  def resolve({owner, result}, tenant, provider, name) do
    send(owner, {:resolved, tenant, provider, name})

    case result do
      :missing -> {:error, :not_found}
      :crash -> raise "private-sentinel"
      _ -> {:ok, result}
    end
  end

  defp request(actor, tenant, result),
    do: VoiceCatalog.request(actor, tenant, @scope, :list, %{}, options(result))

  defp options(result), do: [provider_credential_repository: {__MODULE__, {self(), result}}]

  defp credential(owner) do
    %ResolvedProviderCredential{
      credential: %ProviderCredential{
        id: "credential-1",
        tenant_key: ProviderCredential.owner_key(owner),
        owner: ProviderCredential.owner_tag(owner),
        provider: "morse_code_api",
        name: "speech",
        auth_kind: "api_key"
      },
      payload: %{"api_key" => "private-test-key"}
    }
  end

  defp actor(extra \\ []) do
    %UserPrincipal{
      user_public_id: "user",
      session_public_id: "session",
      account_kind: :member,
      grants: MapSet.new(["call_specs.read" | extra]),
      assigned_tenants: %{@tenant => :read},
      all_tenant_actions: MapSet.new()
    }
  end
end
