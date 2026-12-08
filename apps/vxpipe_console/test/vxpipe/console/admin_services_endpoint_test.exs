defmodule Vxpipe.Console.AdminServicesEndpointTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3]

  alias Vxpipe.Calls.{ProviderCredential, TelephonyService, Tenant}
  alias Vxpipe.Console.Test.FakeUserIdentity

  @endpoint Vxpipe.Console.Endpoint
  @tenant_key "AAAAAAAAAAAAAAAA"

  setup do
    original_calls = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)
    original_backend = Application.get_env(:vxpipe_console, :user_identity_backend)

    on_exit(fn ->
      Application.put_env(:vxpipe_calls, Vxpipe.Calls, original_calls)

      if original_backend,
        do: Application.put_env(:vxpipe_console, :user_identity_backend, original_backend),
        else: Application.delete_env(:vxpipe_console, :user_identity_backend)
    end)

    Application.put_env(:vxpipe_console, :user_identity_backend, FakeUserIdentity)
    configure_credential_validator(:ok)
    :ok
  end

  test "returns only tenant credential and telephony metadata" do
    tenant = tenant()

    credential = %ProviderCredential{
      id: "11111111-1111-4111-8111-111111111111",
      tenant_key: @tenant_key,
      provider: "telnyx",
      name: "voice",
      auth_kind: "api_key",
      status: :active,
      secret_hints: %{"api_key" => "8c4a"},
      last_validated_at: ~U[2026-09-17 01:55:00Z],
      inserted_at: ~U[2026-09-17 02:00:00Z],
      updated_at: ~U[2026-09-17 02:00:00Z]
    }

    service = %TelephonyService{
      id: "22222222-2222-4222-8222-222222222222",
      tenant_key: @tenant_key,
      name: "support",
      ingress_key: "support-ingress",
      provider: "telnyx",
      provider_connection_id: "connection-primary",
      credential_id: credential.id,
      public_key: nil,
      outbound_number: "+14155550100",
      answering_machine_detection: :disabled,
      media_token_ttl_ms: 60_000,
      webhook_tolerance_seconds: 300,
      inserted_at: ~U[2026-09-17 02:05:00Z],
      updated_at: ~U[2026-09-17 02:05:00Z]
    }

    configure_admin_repository({:ok, {tenant, [credential], [service], false}})

    conn = authenticate() |> recycle() |> https_get("/api/tenants/#{@tenant_key}/services")

    assert json_response(conn, 200) == %{
             "tenant" => %{"key" => @tenant_key, "name" => "Example tenant", "timezone" => "UTC"},
             "credentials" => [
               %{
                 "id" => credential.id,
                 "provider" => "telnyx",
                 "name" => "voice",
                 "auth_kind" => "api_key",
                 "status" => "active",
                 "credential_preview" => [
                   %{"format" => "last_four", "label" => "API key", "last_four" => "8c4a"}
                 ],
                 "last_validated_at" => "2026-09-17T01:55:00Z",
                 "created_at" => "2026-09-17T02:00:00Z",
                 "updated_at" => "2026-09-17T02:00:00Z"
               }
             ],
             "telephony_services" => [
               %{
                 "id" => service.id,
                 "name" => "support",
                 "provider" => "telnyx",
                 "provider_connection_id" => "connection-primary",
                 "credential_id" => credential.id,
                 "outbound_number" => "+14155550100"
               }
             ],
             "truncated" => false
           }

    refute conn.resp_body =~ "payload"
    refute conn.resp_body =~ "encryption_key"
    assert_received {:operator_services_requested, @tenant_key}
  end

  test "saves supported credentials without requiring an upstream test or claiming validation" do
    configure_credential_validator({:error, :provider_credential_rejected})

    for {provider, values, expected_kind, expected_payload} <- [
          {"rime", %{"api_key" => "rime-private"}, "api_key", %{"api_key" => "rime-private"}},
          {"assemblyai", %{"api_key" => "synthetic-assemblyai"}, "api_key",
           %{"api_key" => "synthetic-assemblyai"}},
          {"assemblyai", %{"api_key" => "synthetic-assemblyai-eu", "region" => "eu"}, "api_key",
           %{"api_key" => "synthetic-assemblyai-eu", "region" => "eu"}},
          {"cartesia", %{"api_key" => "synthetic-cartesia"}, "api_key",
           %{"api_key" => "synthetic-cartesia"}},
          {"elevenlabs", %{"api_key" => "synthetic-elevenlabs"}, "api_key",
           %{"api_key" => "synthetic-elevenlabs"}},
          {"deepseek", %{"api_key" => "synthetic-deepseek"}, "api_key",
           %{"api_key" => "synthetic-deepseek"}},
          {"openrouter", %{"api_key" => "synthetic-openrouter"}, "api_key",
           %{"api_key" => "synthetic-openrouter"}},
          {"mistral", %{"api_key" => "synthetic-mistral"}, "api_key",
           %{"api_key" => "synthetic-mistral"}},
          {"fireworks", %{"api_key" => "synthetic-fireworks"}, "api_key",
           %{"api_key" => "synthetic-fireworks"}},
          {"google", %{"api_key" => "google-private"}, "api_key",
           %{"api_key" => "google-private"}},
          {"deepgram", %{"api_key" => "deepgram-private"}, "api_key",
           %{"api_key" => "deepgram-private"}},
          {"zenmux", %{"api_key" => "zenmux-private"}, "api_key",
           %{"api_key" => "zenmux-private"}},
          {"telnyx", %{"api_key" => "telnyx-private"}, "api_key",
           %{"api_key" => "telnyx-private"}},
          {"telnyx", %{"api_key" => "telnyx-private", "public_key" => Base.encode64(<<1::256>>)},
           "api_key",
           %{"api_key" => "telnyx-private", "public_key" => Base.encode64(<<1::256>>)}},
          {"twilio",
           %{
             "account_sid" => "AC11111111111111111111111111111111",
             "auth_token" => "twilio-private"
           }, "account_sid_auth_token",
           %{
             "account_sid" => "AC11111111111111111111111111111111",
             "auth_token" => "twilio-private"
           }}
        ] do
      returned = %ProviderCredential{
        id: "11111111-1111-4111-8111-111111111111",
        tenant_key: @tenant_key,
        provider: provider,
        name: provider,
        auth_kind: expected_kind,
        last_validated_at: nil,
        inserted_at: ~U[2026-09-17 02:00:00Z],
        updated_at: ~U[2026-09-17 02:00:00Z]
      }

      configure_credential_repository({:ok, returned})
      authenticated = authenticate()
      csrf = admin_csrf(authenticated)
      returned_id = returned.id
      secrets = values |> Map.delete("region") |> Map.values()

      log =
        capture_log([level: :debug], fn ->
          response =
            authenticated
            |> recycle()
            |> put_req_header("x-csrf-token", csrf)
            |> post("https://localhost/api/tenants/#{@tenant_key}/credentials", %{
              "provider" => provider,
              "values" => values
            })

          assert %{
                   "credential" => %{
                     "id" => ^returned_id,
                     "provider" => ^provider,
                     "name" => ^provider,
                     "auth_kind" => ^expected_kind,
                     "last_validated_at" => nil,
                     "status" => "active"
                   }
                 } = json_response(response, 201)

          for secret <- secrets, do: refute(response.resp_body =~ secret)
        end)

      for secret <- secrets, do: refute(log =~ secret)
      assert_received {:operator_credential_created, created, ^expected_payload}

      refute_received {:operator_credential_validated, ^provider, ^expected_kind,
                       ^expected_payload}

      assert created.tenant_key == @tenant_key
      assert created.provider == provider
      assert created.name == provider
    end
  end

  test "updates an exact credential and returns only safe preview metadata" do
    returned = %ProviderCredential{
      id: "11111111-1111-4111-8111-111111111111",
      tenant_key: @tenant_key,
      provider: "twilio",
      name: "twilio",
      auth_kind: "account_sid_auth_token",
      version: 2,
      secret_hints: %{"account_sid" => "1111"},
      inserted_at: ~U[2026-09-17 02:00:00Z],
      updated_at: ~U[2026-09-18 02:00:00Z]
    }

    configure_credential_repository({:ok, returned})
    authenticated = authenticate()
    csrf = admin_csrf(authenticated)
    returned_id = returned.id

    response =
      authenticated
      |> recycle()
      |> put_req_header("x-csrf-token", csrf)
      |> patch(
        "https://localhost/api/tenants/#{@tenant_key}/credentials/#{returned.id}",
        %{
          "provider" => "twilio",
          "values" => %{
            "account_sid" => "AC11111111111111111111111111111111",
            "auth_token" => "replacement-private"
          }
        }
      )

    assert %{
             "credential" => %{
               "id" => ^returned_id,
               "name" => "twilio",
               "credential_preview" => [
                 %{"format" => "last_four", "label" => "Account SID", "last_four" => "1111"},
                 %{"format" => "masked", "label" => "Auth token"}
               ]
             }
           } = json_response(response, 200)

    refute response.resp_body =~ "replacement-private"

    assert_received {:operator_credential_replaced, @tenant_key, credential_id, "twilio",
                     "account_sid_auth_token", _payload, nil}

    assert credential_id == returned.id
  end

  test "preserves not-found, unavailable, conflict, invalid, CSRF, and anonymous outcomes" do
    configure_admin_repository({:error, :tenant_not_found})

    missing =
      authenticate() |> recycle() |> https_get("/api/tenants/#{@tenant_key}/services")

    assert json_response(missing, 404) == %{"error" => %{"code" => "tenant_not_found"}}

    configure_admin_repository({:error, :database_unavailable})

    unavailable =
      authenticate() |> recycle() |> https_get("/api/tenants/#{@tenant_key}/services")

    assert json_response(unavailable, 503) == %{
             "error" => %{"code" => "service_directory_unavailable"}
           }

    authenticated = authenticate()
    csrf = admin_csrf(authenticated)
    configure_credential_repository({:error, :provider_credential_conflict})

    conflict =
      authenticated
      |> recycle()
      |> put_req_header("x-csrf-token", csrf)
      |> post("https://localhost/api/tenants/#{@tenant_key}/credentials", %{
        "provider" => "google",
        "name" => "primary",
        "values" => %{"api_key" => "duplicate-private"}
      })

    assert json_response(conflict, 409) == %{
             "error" => %{"code" => "credential_already_exists"}
           }

    invalid =
      authenticated
      |> recycle()
      |> put_req_header("x-csrf-token", csrf)
      |> post("https://localhost/api/tenants/#{@tenant_key}/credentials", %{
        "provider" => "unsupported",
        "name" => "primary",
        "values" => %{"api_key" => "private"}
      })

    assert json_response(invalid, 422) == %{"error" => %{"code" => "invalid_credential"}}

    assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
      authenticated
      |> recycle()
      |> then(&%{&1 | private: Map.delete(&1.private, :plug_skip_csrf_protection)})
      |> put_req_header("x-csrf-token", "invalid")
      |> post("https://localhost/api/tenants/#{@tenant_key}/credentials", %{
        "provider" => "google",
        "name" => "primary",
        "values" => %{"api_key" => "private"}
      })
    end

    anonymous = https_get("/api/tenants/#{@tenant_key}/services")

    assert json_response(anonymous, 401) == %{
             "error" => %{"code" => "session_required"}
           }
  end

  test "filters malformed credential values before validation logs them" do
    authenticated = authenticate()
    csrf = admin_csrf(authenticated)
    nested_secret = "synthetic-private-value"
    scalar_secret = "synthetic-scalar-private-value"

    log =
      capture_log([level: :debug], fn ->
        for values <- [%{"apiKey" => nested_secret}, scalar_secret] do
          response =
            authenticated
            |> recycle()
            |> put_req_header("x-csrf-token", csrf)
            |> post("https://localhost/api/tenants/#{@tenant_key}/credentials", %{
              "provider" => "google",
              "name" => "primary",
              "values" => values
            })

          assert json_response(response, 422) == %{
                   "error" => %{"code" => "invalid_credential"}
                 }
        end
      end)

    refute log =~ nested_secret
    refute log =~ scalar_secret
    assert log =~ ~s("values" => "[FILTERED]")
  end

  test "tests credentials without storing them" do
    configure_credential_validator({:error, :provider_credential_rejected})
    path = "https://localhost/api/tenants/#{@tenant_key}/credentials/test"

    body = %{
      "provider" => "google",
      "values" => %{"api_key" => "rejected-private"}
    }

    anonymous = post(build_conn(), path, body)
    assert anonymous.status in [401, 403]
    refute_received {:operator_credential_validated, _, _, _}

    authenticated = authenticate()
    csrf = admin_csrf(authenticated)

    assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
      authenticated
      |> recycle()
      |> then(&%{&1 | private: Map.delete(&1.private, :plug_skip_csrf_protection)})
      |> post(path, body)
    end

    refute_received {:operator_credential_validated, _, _, _}

    response =
      authenticated
      |> recycle()
      |> put_req_header("x-csrf-token", csrf)
      |> post(path, body)

    assert json_response(response, 422) == %{
             "error" => %{"code" => "credential_rejected"}
           }

    refute_received {:operator_credential_created, _, _}

    configure_credential_validator(:ok)

    accepted =
      authenticated
      |> recycle()
      |> put_req_header("x-csrf-token", csrf)
      |> post(path, %{
        "provider" => "google",
        "values" => %{"api_key" => "accepted-private"}
      })

    assert json_response(accepted, 200) == %{"status" => "valid"}

    assert_received {:operator_credential_validated, "google", "api_key",
                     %{"api_key" => "accepted-private"}}

    refute_received {:operator_credential_created, _, _}
  end

  test "tests an owned saved credential with partial overrides without writing" do
    id = "11111111-1111-4111-8111-111111111111"
    authenticated = authenticate()
    csrf = admin_csrf(authenticated)

    for {scope, owner_tag} <- [
          {"platform", :platform},
          {"tenants/#{@tenant_key}", {:tenant, @tenant_key}}
        ],
        prefix <- ["/api", "/admin/api"] do
      saved = %ProviderCredential{
        id: id,
        tenant_key: ProviderCredential.owner_key(owner_tag),
        owner: owner_tag,
        provider: "assemblyai",
        name: "speech",
        auth_kind: "api_key",
        last_validated_at: ~U[2026-11-28 10:00:00Z]
      }

      configure_credential_repository(
        {:ok,
         %Vxpipe.Calls.ResolvedProviderCredential{
           credential: saved,
           payload: %{"api_key" => "synthetic-saved-4321", "region" => "us"}
         }}
      )

      post_test = fn path, values ->
        authenticated
        |> recycle()
        |> put_req_header("x-csrf-token", csrf)
        |> post("https://localhost#{prefix}/#{path}/credentials/#{id}/test", %{"values" => values})
      end

      assert json_response(post_test.(scope, %{"region" => "eu"}), 200) == %{"status" => "valid"}

      assert_received {:operator_credential_validated, "assemblyai", "api_key",
                       %{"api_key" => "synthetic-saved-4321", "region" => "eu"}}

      assert json_response(post_test.(scope, %{}), 200) == %{"status" => "valid"}

      assert_received {:operator_credential_validated, "assemblyai", "api_key",
                       %{"api_key" => "synthetic-saved-4321", "region" => "us"}}

      other = if scope == "platform", do: "tenants/#{@tenant_key}", else: "platform"

      assert json_response(post_test.(other, %{}), 404) ==
               %{"error" => %{"code" => "credential_not_found"}}

      refute_received {:operator_credential_replaced, _, _, _, _, _, _}
    end
  end

  test "rejects an empty credential patch without writing" do
    authenticated = authenticate()

    response =
      authenticated
      |> recycle()
      |> put_req_header("x-csrf-token", admin_csrf(authenticated))
      |> patch("https://localhost/api/platform/credentials/shared-id", %{
        "provider" => "google",
        "values" => %{}
      })

    assert json_response(response, 422) == %{"error" => %{"code" => "invalid_credential"}}
    refute_received {:operator_credential_replaced, _, _, _, _, _, _}
  end

  test "reports unsupported and temporarily unavailable credential tests separately" do
    authenticated = authenticate()
    csrf = admin_csrf(authenticated)

    for {result, status, code} <- [
          {{:error, :provider_validation_unsupported}, 501, "credential_validation_unsupported"},
          {{:error, :provider_validation_unavailable}, 503, "credential_validation_unavailable"}
        ] do
      configure_credential_validator(result)

      response =
        authenticated
        |> recycle()
        |> put_req_header("x-csrf-token", csrf)
        |> post("https://localhost/api/platform/credentials/test", %{
          "provider" => "google",
          "name" => "shared-model",
          "values" => %{"api_key" => "private"}
        })

      assert json_response(response, status) == %{"error" => %{"code" => code}}
      refute_received {:operator_credential_created, _, _}
    end
  end

  test "creates a named platform credential through the protected operator endpoint" do
    credential = %ProviderCredential{
      id: "11111111-1111-4111-8111-111111111111",
      owner: :platform,
      tenant_key: nil,
      provider: "google",
      name: "shared-model",
      auth_kind: "api_key"
    }

    configure_credential_repository({:ok, credential})

    body = %{
      "provider" => "google",
      "name" => "shared-model",
      "values" => %{"api_key" => "platform-example-key"}
    }

    anonymous = post(build_conn(), "https://localhost/api/platform/credentials", body)
    assert anonymous.status in [401, 403]
    refute_received {:operator_credential_created, _, _}

    authenticated = authenticate() |> recycle() |> https_get("/account")
    [_, csrf] = Regex.run(~r/<meta name="csrf-token" content="([^"]+)"/, authenticated.resp_body)

    assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
      authenticated
      |> recycle()
      |> then(&%{&1 | private: Map.delete(&1.private, :plug_skip_csrf_protection)})
      |> post("https://localhost/api/platform/credentials", body)
    end

    refute_received {:operator_credential_created, _, _}

    response =
      authenticated
      |> recycle()
      |> then(&%{&1 | private: Map.delete(&1.private, :plug_skip_csrf_protection)})
      |> put_req_header("x-csrf-token", csrf)
      |> post("https://localhost/api/platform/credentials", body)

    assert %{"credential" => %{"name" => "shared-model", "id" => id}} =
             json_response(response, 201)

    assert id == credential.id
    refute response.resp_body =~ "platform-example-key"

    assert_received {:operator_credential_created,
                     %ProviderCredential{owner: :platform, tenant_key: nil, name: "shared-model"},
                     _payload}
  end

  test "lists platform and inherited bindings using operator authority" do
    previous_origin = Application.fetch_env!(:vxpipe_console, :service_public_origin)

    Application.put_env(
      :vxpipe_console,
      :service_public_origin,
      "https://callbacks.example.test/voice"
    )

    on_exit(fn ->
      Application.put_env(:vxpipe_console, :service_public_origin, previous_origin)
    end)

    binding = %{
      provider: "google",
      name: "shared-model",
      source: :platform,
      status: :connected,
      credential_id: "shared-id",
      platform_available: true,
      saved_fields: ["api_key"],
      last_validated_at: nil
    }

    configure_credential_repository(
      {:ok, %{tenant: %{key: @tenant_key, name: "Example tenant"}, bindings: [binding]}}
    )

    conn =
      authenticate()
      |> recycle()
      |> https_get("/api/tenants/#{@tenant_key}/service-bindings")

    assert %{"bindings" => [%{"source" => "platform", "name" => "shared-model"}]} =
             json_response(conn, 200)

    assert_received {:operator_bindings_requested, @tenant_key}

    assert json_response(conn, 200)["webhook_urls"] == %{
             "platform" => "https://callbacks.example.test/voice/webhooks/platform/telnyx",
             "tenant" =>
               "https://callbacks.example.test/voice/webhooks/tenants/#{@tenant_key}/telnyx"
           }

    assert json_response(conn, 200)["provider_capabilities"] == %{
             "inworld" => ["credential", "credential_validation", "stt", "tts"],
             "sarvam" => ["credential", "credential_validation", "stt", "tts"],
             "assemblyai" => ["credential", "stt", "tts"],
             "minimax" => ["credential", "credential_validation", "tts"],
             "cartesia" => ["credential", "stt", "tts"],
             "fish_audio" => ["credential", "stt", "tts"],
             "elevenlabs" => ["credential", "sts", "stt", "tts"],
             "deepgram" => ["credential", "credential_validation", "stt", "tts"],
             "mistral" => ["credential", "credential_validation", "llm", "stt", "tts"],
             "deepseek" => ["credential", "credential_validation", "llm"],
             "fireworks" => ["credential", "llm"],
             "google" => [
               "credential",
               "credential_validation",
               "decisions",
               "llm",
               "sts",
               "stt",
               "tts"
             ],
             "jev" => ["credential", "credential_validation", "decisions"],
             "morse" => ["sts", "stt", "tts"],
             "morse_code_api" => ["credential", "credential_validation", "stt", "tts"],
             "openai" => ["credential", "credential_validation", "decisions", "llm", "sts"],
             "openrouter" => ["credential", "credential_validation", "llm"],
             "rime" => ["credential", "credential_validation", "tts"],
             "soniox" => ["credential", "credential_validation", "stt", "tts"],
             "telnyx" => ["credential", "credential_validation", "telephony"],
             "twilio" => ["credential", "credential_validation", "telephony"],
             "zenmux" => ["credential", "credential_validation", "llm", "tts"]
           }

    # Gemini Live uses the existing Google key; credential-free Morse remains
    # outside the credential-backed setup catalog.
    assert "sts" in json_response(conn, 200)["provider_capabilities"]["google"]
    refute "credential" in json_response(conn, 200)["provider_capabilities"]["morse"]

    refute conn.resp_body =~ "payload"

    configure_credential_repository({:ok, %{tenant: nil, bindings: [binding]}})

    conn = authenticate() |> recycle() |> https_get("/api/platform/services")

    assert %{"tenant" => nil, "bindings" => [%{"source" => "platform"}]} =
             json_response(conn, 200)

    assert_received {:operator_bindings_requested, :platform}

    assert json_response(conn, 200)["webhook_urls"] == %{
             "platform" => "https://callbacks.example.test/voice/webhooks/platform/telnyx",
             "tenant" => nil
           }

    assert https_get("/api/platform/services").status == 401
    refute_received {:operator_bindings_requested, _}
  end

  test "a connection modal reads only its own binding and provider catalog" do
    binding = fn provider, source ->
      %{
        provider: provider,
        name: provider,
        source: source,
        status: :connected,
        credential_id: "#{provider}-id",
        platform_available: source == :platform,
        saved_fields: ["api_key"],
        settings: %{"region" => "eu"},
        secret_hints: %{"api_key" => "4321"},
        last_validated_at: nil
      }
    end

    tenant = %{key: @tenant_key, name: "Example tenant"}

    for {path, scope, directory} <- [
          {"tenants/#{@tenant_key}/service-bindings", @tenant_key,
           %{
             tenant: tenant,
             bindings: [binding.("assemblyai", :tenant), binding.("google", :tenant)]
           }},
          {"platform/services", :platform,
           %{
             tenant: nil,
             bindings: [binding.("assemblyai", :platform), binding.("google", :platform)]
           }}
        ],
        prefix <- ["/api", "/admin/api"] do
      configure_credential_repository({:ok, directory})

      response =
        authenticate()
        |> recycle()
        |> https_get("#{prefix}/#{path}/assemblyai/assemblyai")
        |> json_response(200)

      assert_received {:operator_binding_requested, ^scope, "assemblyai", "assemblyai"}
      refute_received {:operator_bindings_requested, _}

      assert [%{"provider" => "assemblyai", "settings" => %{"region" => "eu"}}] =
               response["bindings"]

      assert Map.keys(response["provider_capabilities"]) == ["assemblyai"]

      assert response["model_catalog"]
             |> Map.values()
             |> Enum.flat_map(&Map.keys/1)
             |> Enum.uniq()
             |> Enum.all?(&(&1 == "assemblyai"))

      assert Map.has_key?(response, "webhook_urls")
      refute JSON.encode!(response) =~ "google"

      missing =
        authenticate()
        |> recycle()
        |> https_get("#{prefix}/#{path}/deepgram/deepgram")
        |> json_response(200)

      assert missing["bindings"] == []
      assert Map.keys(missing["provider_capabilities"]) == ["deepgram"]

      assert authenticate()
             |> recycle()
             |> https_get("#{prefix}/#{path}/not-a-provider/x")
             |> json_response(404) == %{"error" => %{"code" => "provider_not_found"}}
    end
  end

  test "webhook copy addresses read the saved origin and preserve the explicit override" do
    previous = Application.get_env(:vxpipe_console, :service_public_url_provider)
    Application.put_env(:vxpipe_console, :service_public_url_provider, __MODULE__)

    on_exit(fn ->
      Application.put_env(:vxpipe_console, :service_public_url_provider, previous)
    end)

    configure_credential_repository({:ok, %{tenant: nil, bindings: []}})
    auth = authenticate()

    for origin <- ["https://first.example.test:8443", "https://second.example.test"] do
      Process.put(:installation_test_origin, {:ok, origin})
      response = auth |> recycle() |> https_get("/api/platform/services") |> json_response(200)
      assert response["webhook_urls"]["platform"] == origin <> "/webhooks/platform/telnyx"
    end

    Process.put(:installation_test_origin, {:error, :unavailable})
    assert auth |> recycle() |> https_get("/api/platform/services") |> json_response(503)
    Application.put_env(:vxpipe_console, :service_public_url_provider, nil)
    response = auth |> recycle() |> https_get("/api/platform/services") |> json_response(200)

    assert response["webhook_urls"]["platform"] ==
             Application.fetch_env!(:vxpipe_console, :service_public_origin) <>
               "/webhooks/platform/telnyx"
  end

  def public_url, do: Process.get(:installation_test_origin)

  test "platform replacement requires CSRF and preserves exact credential identity" do
    credential = %ProviderCredential{
      id: "shared-id",
      owner: :platform,
      tenant_key: nil,
      provider: "google",
      name: "shared-model",
      auth_kind: "api_key"
    }

    configure_credential_repository({:ok, credential})
    authenticated = authenticate() |> recycle() |> https_get("/account")
    [_, csrf] = Regex.run(~r/<meta name="csrf-token" content="([^"]+)"/, authenticated.resp_body)

    conn =
      authenticated
      |> recycle()
      |> then(&%{&1 | private: Map.delete(&1.private, :plug_skip_csrf_protection)})

    body = %{"provider" => "google", "values" => %{"api_key" => "platform-replacement"}}

    assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
      patch(conn, "https://localhost/api/platform/credentials/shared-id", body)
    end

    refute_received {:operator_credential_replaced, _, _, _, _, _, _}

    updated =
      conn
      |> put_req_header("x-csrf-token", csrf)
      |> patch("https://localhost/api/platform/credentials/shared-id", body)

    assert %{"credential" => %{"id" => "shared-id", "name" => "shared-model"}} =
             json_response(updated, 200)

    refute updated.resp_body =~ "platform-replacement"

    assert_received {:operator_credential_replaced, :platform, "shared-id", "google", "api_key",
                     _, _}
  end

  test "credential deletion requires an operator session and CSRF and preserves exact ownership" do
    for {scope, prefix} <- [{@tenant_key, "tenants/#{@tenant_key}"}, {:platform, "platform"}] do
      path = "https://localhost/admin/api/#{prefix}/credentials/exact-id"
      configure_credential_repository(:ok)
      assert json_response(delete(build_conn(), path), 401)
      refute_received {:operator_credential_deleted, _, _}

      authenticated = authenticate() |> recycle() |> https_get("/account")

      [_, csrf] =
        Regex.run(~r/<meta name="csrf-token" content="([^"]+)"/, authenticated.resp_body)

      conn =
        authenticated
        |> recycle()
        |> then(&%{&1 | private: Map.delete(&1.private, :plug_skip_csrf_protection)})

      assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn -> delete(conn, path) end
      refute_received {:operator_credential_deleted, _, _}
      response = conn |> put_req_header("x-csrf-token", csrf) |> delete(path)
      assert response.status == 204
      assert response.resp_body == ""
      assert_received {:operator_credential_deleted, ^scope, "exact-id"}

      for {reason, status, code} <- [
            {:invalid_provider_credential_id, 422, "invalid_credential"},
            {:provider_credential_not_found, 404, "provider_credential_not_found"},
            {:provider_credential_in_use, 409, "provider_credential_in_use"},
            {{:storage_failed, "private-detail"}, 503, "credential_store_unavailable"}
          ] do
        configure_credential_repository({:error, reason})
        failed = conn |> put_req_header("x-csrf-token", csrf) |> delete(path)
        assert json_response(failed, status) == %{"error" => %{"code" => code}}
        refute failed.resp_body =~ "private-detail"
        assert_received {:operator_credential_deleted, ^scope, "exact-id"}
      end
    end
  end

  test "tenant credential creation preserves an explicit named binding" do
    returned = %ProviderCredential{
      id: "named-id",
      tenant_key: @tenant_key,
      provider: "google",
      name: "named-model",
      auth_kind: "api_key"
    }

    configure_credential_repository({:ok, returned})
    authenticated = authenticate()
    csrf = admin_csrf(authenticated)

    response =
      authenticated
      |> recycle()
      |> put_req_header("x-csrf-token", csrf)
      |> post("https://localhost/api/tenants/#{@tenant_key}/credentials", %{
        "provider" => "google",
        "name" => "named-model",
        "values" => %{"api_key" => "synthetic-named"}
      })

    assert json_response(response, 201)["credential"]["name"] == "named-model"

    assert_received {:operator_credential_created,
                     %{name: "named-model", tenant_key: @tenant_key}, _}
  end

  defp tenant do
    %Tenant{
      key: @tenant_key,
      name: "Example tenant",
      inserted_at: ~U[2026-09-17 01:00:00Z]
    }
  end

  defp authenticate do
    post(build_conn(), "https://localhost/auth/api/login", %{
      "email" => FakeUserIdentity.email(),
      "password" => FakeUserIdentity.password()
    })
  end

  defp admin_csrf(authenticated) do
    page = authenticated |> recycle() |> https_get("/account")
    [_, token] = Regex.run(~r/<meta name="csrf-token" content="([^"]+)"/, page.resp_body)
    token
  end

  defp https_get(conn \\ build_conn(), path), do: get(conn, "https://localhost#{path}")

  defp configure_admin_repository(result) do
    update_calls(:admin_repository, {Vxpipe.Console.Test.AdminRepository, {self(), result}})
  end

  defp configure_credential_repository(result) do
    update_calls(:provider_credential_repository, {
      Vxpipe.Console.Test.OperatorCredentialRepository,
      {self(), result}
    })
  end

  defp configure_credential_validator(result) do
    update_calls(:provider_credential_validator, {
      Vxpipe.Console.Test.OperatorCredentialValidator,
      {self(), result}
    })
  end

  defp update_calls(key, value) do
    settings = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)
    Application.put_env(:vxpipe_calls, Vxpipe.Calls, Keyword.put(settings, key, value))
  end
end
