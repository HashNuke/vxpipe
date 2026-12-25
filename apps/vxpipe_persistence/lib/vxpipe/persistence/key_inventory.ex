defmodule Vxpipe.Persistence.KeyInventory do
  @moduledoc "Includes revoked credentials, historical destinations and pending OAuth attempts."

  @columns [
    ["provider_credentials", "encryption_key_id"],
    ["tenant_mcp_connections", "encryption_key_id"],
    ["tenant_mcp_oauth_attempts", "encryption_key_id"],
    ["tenant_webhook_keys", "key_id"],
    ["telephony_services", "sip_key_id"],
    ["sip_accounts", "key_id"],
    ["data_destinations", "key_id"]
  ]

  def columns, do: @columns

  def counts(repo) do
    Map.new(@columns, fn [table, column] ->
      query = "SELECT #{column}, count(*) FROM #{table} WHERE #{column} IS NOT NULL GROUP BY 1"
      rows = repo.query!(query, [], log: false).rows
      {table, Map.new(rows, fn [id, count] -> {id, count} end)}
    end)
  end

  def referenced(repo) do
    repo |> counts() |> Enum.flat_map(fn {_table, ids} -> Map.keys(ids) end) |> MapSet.new()
  end

  def fresh?(repo) do
    result =
      repo.query!("""
        SELECT EXISTS (SELECT 1 FROM authentication_installations
          WHERE key = 'default' AND bootstrap_mode = 'first_run' AND setup_completed_at IS NULL)
          AND NOT EXISTS (SELECT 1 FROM users)
          AND NOT EXISTS (SELECT 1 FROM tenants)
          AND NOT EXISTS (SELECT 1 FROM installation_setups)
      """)

    result.rows == [[true]] and MapSet.size(referenced(repo)) == 0
  end
end
