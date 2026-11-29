defmodule Vxpipe.Providers.SonioxTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Providers.Registry

  test "regional credentials build the corresponding authenticated model-list request" do
    assert {:ok, credential} = Registry.resolve_capability("soniox", :credential)
    assert {:ok, validation} = Registry.resolve_capability("soniox", :credential_validation)

    for {region, host} <- [
          {"us", "api.soniox.com"},
          {"eu", "api.eu.soniox.com"},
          {"jp", "api.jp.soniox.com"},
          {"in", "api.in.soniox.com"}
        ] do
      payload = %{"api_key" => "example", "region" => region}
      assert :ok = credential.validate("api_key", payload)
      assert {:ok, request} = validation.request("api_key", payload)
      assert request[:method] == :get
      assert request[:url] == "https://#{host}/v1/models"
      assert {"authorization", "Bearer example"} in request[:headers]
    end
  end

  test "rejects missing or unrecognized regions, extra fields and invalid keys" do
    assert {:ok, credential} = Registry.resolve_capability("soniox", :credential)

    for payload <- [
          %{"api_key" => "example"},
          %{"api_key" => "example", "region" => "other"},
          %{"api_key" => "example", "region" => "us", "url" => "other"},
          %{"api_key" => "bad\nkey", "region" => "us"}
        ] do
      assert {:error, :invalid_provider_auth} = credential.validate("api_key", payload)
    end
  end
end
