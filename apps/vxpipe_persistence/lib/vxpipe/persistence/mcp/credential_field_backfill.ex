defmodule Vxpipe.Persistence.MCP.CredentialFieldBackfill do
  @moduledoc "Populates field-presence metadata for pre-existing MCP connections during migration."
  import Ecto.Query
  alias Vxpipe.Calls.MCPCredentialFields
  alias Vxpipe.Persistence.MCP.SecretCipher
  alias Vxpipe.Persistence.Schema.MCPConnection

  @private [log: false, telemetry_event: nil]

  def run(repo, keyring) do
    query =
      from(c in MCPConnection,
        left_join: t in assoc(c, :tenant),
        where: c.status == "connected" and is_nil(c.credential_fields),
        select:
          {c.id, t.key, c.public_id, c.generation, c.auth_method, c.encryption_key_id,
           c.encrypted_payload}
      )

    query
    |> repo.stream([max_rows: 32] ++ @private)
    |> Enum.each(fn {id, tenant, public_id, generation, method, key_id, payload} ->
      identity = %{
        tenant_key: tenant || :platform,
        connection_id: public_id,
        generation: generation,
        auth_method: method,
        purpose: "connection"
      }

      case SecretCipher.decrypt(keyring, identity, key_id, payload) do
        {:ok, secrets} ->
          current =
            from(c in MCPConnection,
              where: c.id == ^id and c.generation == ^generation and is_nil(c.credential_fields)
            )

          repo.update_all(
            current,
            [set: [credential_fields: MCPCredentialFields.from_secrets(method, secrets)]],
            @private
          )

        {:error, _} ->
          :ok
      end
    end)
  end
end
