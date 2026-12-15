defmodule Vxpipe.Persistence.SIPDirectory do
  @moduledoc false

  import Ecto.Query
  alias Vxpipe.Persistence.Schema.{ProviderCredential, TelephonyService}
  alias Vxpipe.Persistence.SIPCredentialStore

  @private [log: false, telemetry_event: nil]

  def list(repo, context, tenant, parent, usage?, metadata) do
    rows =
      repo.all(
        from(s in TelephonyService,
          join: t in assoc(s, :tenant),
          join: c in ProviderCredential,
          on: c.public_id == s.credential_id and c.tenant_id == t.id,
          where:
            t.key == ^tenant and c.public_id == ^parent and c.scope == "tenant" and
              c.provider == "telnyx" and c.name == "telnyx" and s.provider == "telnyx" and
              s.connection_type == "sip" and is_nil(s.credential_name),
          order_by: s.name,
          limit: 101
        ),
        @private
      )

    if length(rows) > 100 do
      {:error, :telephony_services_unavailable}
    else
      counts = if usage? and rows != [], do: usage(repo, tenant), else: %{}
      {:ok, Enum.map(rows, &project(context, metadata.(&1), &1, counts))}
    end
  end

  defp project(context, service, row, counts) do
    id = if row.sip_ciphertext, do: row.sip_credential_id

    %{
      service: row.name,
      trunk: row.provider_connection_id,
      id: id,
      username: username(context, service, row, id),
      flows: Map.get(counts, id, 0)
    }
  end

  # Preserve the ID of an unreadable entry so it can be removed under the
  # ordinary usage guard. Never turn decryption failure into an empty slot.
  defp username(_, _, _, nil), do: nil

  defp username(context, service, row, id) do
    case SIPCredentialStore.apply_operation(context, service, row, {:fetch, id}) do
      {:ok, login} -> login.username
      {:error, _} -> nil
    end
  end

  # Count a flow once even when both its latest draft and published revision
  # use the login, or multiple participants reference the same login.
  defp usage(repo, tenant) do
    sql = """
    SELECT participant.value #>> '{connection,sip_credential_id}', count(DISTINCT f.id)
    FROM flows f
    JOIN tenants t ON t.id = f.tenant_id
    JOIN flow_revisions r ON r.flow_id = f.id AND
      (r.id = f.published_revision_id OR r.revision =
        (SELECT max(v.revision) FROM flow_revisions v WHERE v.flow_id = f.id))
    CROSS JOIN LATERAL jsonb_each(CASE WHEN jsonb_typeof(r.source->'participants') = 'object'
      THEN r.source->'participants' ELSE '{}'::jsonb END) participant
    WHERE t.key = $1 AND participant.value->'connection' ? 'sip_credential_id'
    GROUP BY 1
    """

    result = repo.query!(sql, [tenant], @private)
    Map.new(result.rows, fn [id, count] -> {id, count} end)
  end
end
