defmodule Vxpipe.Providers.MorseCodeApi.CredentialTest do
  use ExUnit.Case, async: false

  alias Vxpipe.Providers.MorseCodeApi.{Credential, Endpoint}

  test "accepts caller-chosen header-safe keys without provider ownership rules" do
    for key <- ["synthetic", "my compatibility key"] do
      assert :ok = Credential.validate("api_key", %{"api_key" => key})
    end

    for key <- [
          "clé-morse",
          nil,
          "",
          "  ",
          "\r\ninjected: value",
          <<0>>,
          <<127>>,
          <<255>>,
          String.duplicate("x", 8_193)
        ] do
      assert {:error, :invalid_provider_auth} =
               Credential.validate("api_key", %{"api_key" => key})
    end

    assert {:error, :invalid_provider_auth} = Credential.validate("bearer", %{"api_key" => "key"})

    assert {:error, :invalid_provider_auth} =
             Credential.validate("api_key", %{
               "api_key" => "key",
               "endpoint" => "https://example.com"
             })

    assert Credential.auth_kind() == "api_key"

    assert Credential.preview_fields() == [
             %{field: "api_key", label: "API key", display: :last_four}
           ]
  end

  test "new bindings persist a base URL with no key and keep the hosted default" do
    assert Credential.setting_fields() == ["base_url"]
    assert Credential.setting_defaults() == %{"base_url" => Endpoint.hosted_origin()}
    assert Endpoint.hosted_origin() == "https://morsecode.vxpipe.com"

    assert :ok =
             Credential.validate("api_key", %{"base_url" => "https://morsecode.vxpipe.com"})

    assert :ok =
             Credential.validate("api_key", %{"base_url" => "https://morsecode.vxpipe.com/"})

    for origin <- [
          "https://evil.example",
          "https://morsecode.vxpipe.com/v1",
          "https://morsecode.vxpipe.com?key=secret",
          "http://127.0.0.1:8787",
          "http://morse-api:9876",
          "",
          nil
        ] do
      assert {:error, :invalid_provider_auth} =
               Credential.validate("api_key", %{"base_url" => origin})
    end
  end

  test "tenant origins honor the operator-configured trusted self-hosted origin" do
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

    assert :ok = Credential.validate("api_key", %{"base_url" => "https://morse.example.test"})
    assert :ok = Credential.validate("api_key", %{"base_url" => Endpoint.hosted_origin()})

    assert {:error, :invalid_provider_auth} =
             Credential.validate("api_key", %{"base_url" => "https://other.example"})

    assert {:error, :invalid_provider_auth} =
             Credential.validate("api_key", %{"base_url" => "http://127.0.0.1:8787"})
  end
end
