defmodule Vxpipe.Console.SarvamCredentialValidationTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Console.ProviderCredentialValidator

  test "catalog probe passes the subscription key exactly and classifies redacted failures" do
    for {status, expected} <- [
          {200, :ok},
          {401, {:error, :provider_credential_rejected}},
          {403, {:error, :provider_credential_rejected}},
          {429, {:error, :provider_validation_unavailable}},
          {503, {:error, :provider_validation_unavailable}}
        ] do
      plug = fn conn ->
        assert conn.host == "api.sarvam.ai"
        assert conn.request_path == "/v2/models"
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer fixture"]
        Plug.Conn.send_resp(conn, status, "{}")
      end

      assert ProviderCredentialValidator.validate(
               [request_options: [plug: plug]],
               "sarvam",
               "api_key",
               %{"api_key" => "fixture"}
             ) == expected
    end
  end
end
