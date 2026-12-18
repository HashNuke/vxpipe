defmodule Vxpipe.Persistence.Repo.Migrations.SnapshotSIPAccountDisplay do
  use Ecto.Migration

  def change do
    alter table(:calls) do
      add(:local_account_name, :string)
      add(:local_extension, :string)
    end
  end
end
