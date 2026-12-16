defmodule Vxpipe.Persistence.Repo.Migrations.VariableWriteGrants do
  use Ecto.Migration

  def change do
    create table(:variable_write_grants, primary_key: false) do
      add(:api_key_id, references(:api_keys, on_delete: :delete_all), primary_key: true)
      add(:flow_id, references(:flows, on_delete: :delete_all), primary_key: true)
      add(:fields, :map, null: false)
    end

    create(index(:variable_write_grants, [:flow_id]))
  end
end
