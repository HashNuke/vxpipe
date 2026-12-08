defmodule Vxpipe.Providers.MorseCodeApi.CredentialValidationTest do
  use ExUnit.Case, async: false

  alias Vxpipe.Providers.MorseCodeApi.{CredentialValidation, Endpoint}

  setup do
    previous = Application.fetch_env(:vxpipe_providers, :morse_code_api)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:vxpipe_providers, :morse_code_api, value)
        :error -> Application.delete_env(:vxpipe_providers, :morse_code_api)
      end
    end)
  end

  test "base URL bindings probe the chosen origin with no key" do
    Application.delete_env(:vxpipe_providers, :morse_code_api)

    assert {:error, :provider_validation_unavailable} =
             CredentialValidation.request("api_key", %{"api_key" => "legacy-key"})

    assert {:ok, request} =
             CredentialValidation.request("api_key", %{
               "base_url" => "https://morsecode.vxpipe.com/"
             })

    assert Keyword.fetch!(request, :url) == "https://morsecode.vxpipe.com/v1/models"
    assert Keyword.fetch!(request, :headers) == [{"accept", "application/json"}]
    refute inspect(request) =~ "xi-api-key"
  end

  test "untrusted tenant origins are rejected without a fetch target" do
    Application.delete_env(:vxpipe_providers, :morse_code_api)

    assert {:error, :invalid_provider_auth} =
             CredentialValidation.request("api_key", %{"base_url" => "https://evil.example"})

    assert {:error, :invalid_provider_auth} =
             CredentialValidation.request("api_key", %{"base_url" => "http://127.0.0.1:8787"})
  end

  test "trusted self-hosted origins probe with no key while legacy keys keep their header" do
    Application.put_env(:vxpipe_providers, :morse_code_api,
      base_url: "https://morse.example.test",
      allow_http?: false
    )

    assert {:ok, request} =
             CredentialValidation.request("api_key", %{"base_url" => Endpoint.hosted_origin()})

    assert Keyword.fetch!(request, :url) == Endpoint.hosted_origin() <> "/v1/models"

    assert {:ok, trusted} =
             CredentialValidation.request("api_key", %{
               "base_url" => "https://morse.example.test",
               "api_key" => "legacy-key"
             })

    assert Keyword.fetch!(trusted, :url) == "https://morse.example.test/v1/models"
    assert Keyword.fetch!(trusted, :headers) == [{"accept", "application/json"}]

    assert {:ok, legacy} =
             CredentialValidation.request("api_key", %{"api_key" => "my compatibility key"})

    assert Keyword.fetch!(legacy, :url) == "https://morse.example.test/v1/models"
    assert {"xi-api-key", "my compatibility key"} in Keyword.fetch!(legacy, :headers)
  end
end
