defmodule Vxpipe.Persistence.Repo.Migrations.MarkRetiredDataDestinations do
  use Ecto.Migration

  def change do
    alter table(:data_destinations) do
      add(:retired_at, :utc_datetime_usec)
    end

    create(
      index(:data_destinations, [:retired_at],
        where: "disabled_at IS NULL AND retired_at IS NOT NULL"
      )
    )
  end
end
