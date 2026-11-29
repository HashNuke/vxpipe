defmodule Vxpipe.Console.InworldCredentialValidationTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Console.ProviderCredentialValidator

  test "catalog probe passes the portal credential exactly and classifies redacted failures" do
    for {status, expected} <- [
          {200, :ok},
          {401, {:error, :provider_credential_rejected}},
          {403, {:error, :provider_credential_rejected}},
          {429, {:error, :provider_validation_unavailable}},
          {503, {:error, :provider_validation_unavailable}}
        ] do
      plug = fn conn ->
        assert conn.host == "api.inworld.ai"
        assert conn.request_path == "/llm/v1alpha/models"
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Basic Zml4dHVyZQ=="]
        Plug.Conn.send_resp(conn, status, "{}")
      end

      assert ProviderCredentialValidator.validate(
               [request_options: [plug: plug]],
               "inworld",
               "api_key",
               %{"api_key" => "Zml4dHVyZQ=="}
             ) == expected
    end
  end
end
