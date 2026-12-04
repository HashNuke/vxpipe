defmodule Vxpipe.Persistence.Repo.Migrations.RenameFlowPermissions do
  use Ecto.Migration

  def up, do: rename_permissions("call_specs", "flows")
  def down, do: rename_permissions("flows", "call_specs")

  defp rename_permissions(old, new) do
    execute("""
    INSERT INTO permissions (key, resource, scopes, mutating, requires_read, reserved)
    SELECT replace(key, '#{old}.', '#{new}.'), '#{new}', scopes, mutating,
           replace(requires_read, '#{old}.', '#{new}.'), reserved
    FROM permissions WHERE key IN ('#{old}.read', '#{old}.write')
    """)

    execute("""
    UPDATE role_permissions SET permission_key = replace(permission_key, '#{old}.', '#{new}.')
    WHERE permission_key IN ('#{old}.read', '#{old}.write')
    """)

    execute("DELETE FROM permissions WHERE key IN ('#{old}.read', '#{old}.write')")

    for {table, column, prefix} <- [
          {"oauth_grants", "authority", ""},
          {"oauth_authorization_requests", "snapshot", "authority,"}
        ],
        field <- ["grants", "all_tenant_actions"] do
      path = "'{#{prefix}#{field}}'"

      execute("""
      UPDATE #{table} SET #{column} = jsonb_set(#{column}, #{path}, (
        SELECT jsonb_agg(renamed ORDER BY renamed COLLATE "C") FROM (SELECT CASE action WHEN '#{old}.read' THEN '#{new}.read'
                                     WHEN '#{old}.write' THEN '#{new}.write'
                                     ELSE action END AS renamed
        FROM jsonb_array_elements_text(#{column} #> #{path}) AS actions(action)) AS mapped
      ))
      WHERE (#{column} #> #{path}) ?| ARRAY['#{old}.read', '#{old}.write']
      """)
    end
  end
end
