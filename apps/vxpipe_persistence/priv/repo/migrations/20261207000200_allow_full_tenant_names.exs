defmodule Vxpipe.Persistence.Repo.Migrations.AllowFullTenantNames do
  use Ecto.Migration

  def change do
    alter table(:tenants) do
      modify(:name, :text, null: false, from: {:string, null: false})
    end
  end
end
