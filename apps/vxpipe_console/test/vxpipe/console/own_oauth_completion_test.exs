defmodule Vxpipe.Console.OwnOAuthCompletionTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Console.MCPOAuthCompletion
  alias Vxpipe.MCP.OAuthCallback

  setup_all do
    rsa = :public_key.generate_key({:rsa, 2048, 65_537})
    pem = :public_key.pem_encode([:public_key.pem_entry_encode(:RSAPrivateKey, rsa)])
    key = JOSE.JWK.from_pem(pem)
    %{pem: pem, public: JOSE.JWK.to_public(key)}
  end

  test "callback signs with saved key configuration and keep MCP headers away from tokens",
       data do
    owner = self()
    headers = [%{"name" => "X-Workspace", "value" => "private-workspace"}]

    secrets = %{
      "registration_method" => "own_client",
      "grant_type" => "authorization_code",
      "client_id" => "registered",
      "auth_method" => "private_key_jwt",
      "private_key" => data.pem,
      "algorithm" => "RS256",
      "key_id" => "key-1",
      "signing_algorithms" => ["RS256"],
      "token_endpoint" => "https://auth.example.test/token",
      "resource" => "https://mcp.example.test/mcp",
      "audience" => "calendar-api",
      "token_parameters" => [%{"name" => "organization", "value" => "private-org"}],
      "headers" => headers,
      "code_verifier" => String.duplicate("v", 43),
      "issuer_response_required" => true
    }

    attempt = %Vxpipe.Calls.ResolvedMCPOAuthAttempt{
      attempt: %{
        connection_id: "connection",
        generation: 1,
        issuer: "https://auth.example.test",
        resource: secrets["resource"],
        redirect_uri: "https://console.example.test/oauth/mcp/callback"
      },
      secrets: secrets
    }

    callback = %OAuthCallback{
      state: String.duplicate("s", 43),
      code: "code",
      issuer: attempt.attempt.issuer
    }

    options = [
      dns_resolver: fn _, _ -> {:ok, [{93, 184, 216, 34}]} end,
      request_fun: fn _, {_url, request_headers, _type, body}, _, _ ->
        params = URI.decode_query(body)
        assert params["organization"] == "private-org"
        assert params["audience"] == "calendar-api"
        refute Map.has_key?(params, "headers")
        refute Map.has_key?(params, "private_key")

        refute Enum.any?(request_headers, fn {k, _} ->
                 String.downcase(to_string(k)) == "x-workspace"
               end)

        assert {:ok, claims} =
                 verify_assertion(
                   params["client_assertion"],
                   data.public,
                   "registered",
                   secrets["token_endpoint"]
                 )

        send(owner, {:grant, params["grant_type"], claims["jti"]})

        {:ok,
         {{~c"HTTP/1.1", 200, ~c"OK"}, [],
          JSON.encode!(%{
            "access_token" => "access",
            "refresh_token" => "refresh",
            "expires_in" => 300,
            "token_type" => "Bearer"
          })}}
      end,
      connection_check: fn _, config ->
        send(owner, {:mcp_headers, config.secrets["headers"]})
        {:ok, %{server_name: "Registered MCP", catalog: []}}
      end
    ]

    assert {:ok, resolved} = MCPOAuthCompletion.complete(options, "tenant", callback, attempt)
    assert_receive {:grant, "authorization_code", _assertion_id}
    assert_receive {:mcp_headers, ^headers}
    assert resolved.secrets["private_key"] == data.pem
    refute Map.has_key?(resolved.secrets, "code_verifier")
    refute inspect(resolved) =~ data.pem
  end

  defp verify_assertion(assertion, public_key, client, audience) do
    with {true, payload, _} <- JOSE.JWK.verify_strict(assertion, ["RS256"], public_key),
         {:ok, claims} <- JSON.decode(payload),
         true <- claims["iss"] == client,
         true <- claims["sub"] == client,
         true <- claims["aud"] == audience,
         true <- is_binary(claims["jti"]),
         true <- is_integer(claims["exp"]) and claims["exp"] > System.system_time(:second) - 30 do
      {:ok, claims}
    else
      _ -> {:error, :invalid_assertion}
    end
  rescue
    _ -> {:error, :invalid_assertion}
  catch
    _, _ -> {:error, :invalid_assertion}
  end
end
