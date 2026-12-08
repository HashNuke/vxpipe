defmodule Vxpipe.Calls.MorseCredentialUpdateTest do
  use ExUnit.Case, async: false

  alias Vxpipe.Calls.{OperatorAdministration, ProviderCredential}
  alias Vxpipe.Identity.Principal, as: UserPrincipal

  @tenant "AAAAAAAAAAAAAAAA"

  alias Vxpipe.Calls.TestOperatorCredentialRepository, as: Repository
  alias Vxpipe.Calls.TestOperatorCredentialValidator, as: Validator

  defp legacy_repository do
    credential = %ProviderCredential{
      provider: "morse_code_api",
      name: "default",
      auth_kind: "api_key",
      tenant_key: @tenant,
      owner: {:tenant, @tenant},
      id: "11111111-1111-4111-8111-111111111111"
    }

    Repository.repository(
      self(),
      {:ok, %{credential: credential, payload: %{"api_key" => "legacy-key-4321"}}}
    )
  end

  setup do
    previous = Application.fetch_env(:vxpipe_providers, :morse_code_api)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:vxpipe_providers, :morse_code_api, value)
        :error -> Application.delete_env(:vxpipe_providers, :morse_code_api)
      end
    end)

    Application.put_env(:vxpipe_providers, :morse_code_api,
      base_url: "https://morse.example.test",
      allow_http?: false
    )

    principal = %UserPrincipal{
      user_public_id: "11111111-1111-4111-8111-111111111111",
      session_public_id: "22222222-2222-4222-8222-222222222222",
      account_kind: :member,
      credential_kind: :browser_session,
      grants:
        MapSet.new([
          "calls.read",
          "calls.write",
          "flows.read",
          "flows.write",
          "tenant_services.read",
          "tenant_services.write",
          "tenant_api_keys.write"
        ]),
      assigned_tenants: %{@tenant => :read_write},
      all_tenant_actions: MapSet.new()
    }

    [principal: principal]
  end

  test "validating a saved migration to an explicit URL drops the legacy key", %{
    principal: principal
  } do
    repository = legacy_repository()

    assert :ok =
             OperatorAdministration.validate_saved_credential(
               principal,
               @tenant,
               "11111111-1111-4111-8111-111111111111",
               %{"base_url" => "https://morse.example.test"},
               provider_credential_repository: repository,
               provider_credential_validator: Validator.validator(self(), :ok)
             )

    assert_received {:operator_credential_validated, "morse_code_api", "api_key", merged}
    assert merged == %{"base_url" => "https://morse.example.test"}
    refute Map.has_key?(merged, "api_key")
    refute inspect(merged) =~ "legacy-key-4321"
  end

  test "validating a new untrusted URL fails closed before any network fetch", %{
    principal: principal
  } do
    repository = legacy_repository()

    assert {:error, :invalid_provider_auth} =
             OperatorAdministration.validate_saved_credential(
               principal,
               @tenant,
               "11111111-1111-4111-8111-111111111111",
               %{"base_url" => "https://evil.example"},
               provider_credential_repository: repository,
               provider_credential_validator: Validator.validator(self(), :ok)
             )

    refute_received {:operator_credential_validated, _, _, _}
  end
end
