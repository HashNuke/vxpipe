defmodule Vxpipe.Persistence.Repo.Migrations.AddMcpCredentialFields do
  use Ecto.Migration
  alias Vxpipe.Persistence.MCP.{ConnectionStore, CredentialFieldBackfill}

  def up do
    alter table(:tenant_mcp_connections) do
      add(:credential_fields, {:array, :string})
    end

    flush()

    config = Application.get_env(:vxpipe_calls, Vxpipe.Calls, [])

    with {ConnectionStore, options} <- config[:mcp_connection_repository],
         %Vxpipe.Persistence.CredentialKeyring{} = keyring <- options[:keyring] do
      CredentialFieldBackfill.run(repo(), keyring)
    end
  end

  def down do
    alter table(:tenant_mcp_connections) do
      remove(:credential_fields)
    end
  end
end
