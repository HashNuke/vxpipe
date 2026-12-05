defmodule Vxpipe.Persistence.Repo.Migrations.AddPlatformMcpOwnership do
  use Ecto.Migration

  def up do
    alter table(:tenant_mcp_connections) do
      modify(:tenant_id, :bigint, null: true)
    end

    alter table(:tenant_mcp_oauth_attempts) do
      modify(:tenant_id, :bigint, null: true)
    end

    create(
      unique_index(:tenant_mcp_connections, [:endpoint_identity],
        where: "tenant_id IS NULL",
        name: :tenant_mcp_connections_platform_endpoint_identity_index
      )
    )

    create(
      unique_index(:tenant_mcp_connections, [:directory_id],
        where: "tenant_id IS NULL AND directory_id IS NOT NULL",
        name: :tenant_mcp_connections_platform_directory_id_index
      )
    )
  end

  def down do
    execute("""
    DO $$ BEGIN
      IF EXISTS (SELECT 1 FROM tenant_mcp_connections WHERE tenant_id IS NULL) OR
         EXISTS (SELECT 1 FROM tenant_mcp_oauth_attempts WHERE tenant_id IS NULL) THEN
        RAISE EXCEPTION 'Platform MCP rows require explicit cutover before rollback';
      END IF;
    END $$;
    """)

    drop(
      index(:tenant_mcp_connections, [:directory_id],
        name: :tenant_mcp_connections_platform_directory_id_index
      )
    )

    drop(
      index(:tenant_mcp_connections, [:endpoint_identity],
        name: :tenant_mcp_connections_platform_endpoint_identity_index
      )
    )

    alter table(:tenant_mcp_oauth_attempts) do
      modify(:tenant_id, :bigint, null: false)
    end

    alter table(:tenant_mcp_connections) do
      modify(:tenant_id, :bigint, null: false)
    end
  end
end
