defmodule Vxpipe.Persistence.Repo.Migrations.AddVariableChangedPaths do
  use Ecto.Migration

  def change do
    alter table(:call_variable_snapshots) do
      add(:changed_paths, :map)
    end
  end
end
