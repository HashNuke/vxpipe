defmodule Vxpipe.Persistence.Repo.Migrations.RetireDestinationCredentials do
  use Ecto.Migration

  def up do
    drop(constraint(:data_destinations, :active_destination_callback))

    alter table(:data_destinations) do
      remove(:callback_digest)
    end

    create(
      constraint(:data_destinations, :destination_envelope,
        check:
          "(ciphertext IS NULL AND key_id IS NULL) OR (disabled_at IS NULL AND ciphertext IS NOT NULL AND key_id IS NOT NULL)"
      )
    )
  end

  def down, do: raise("Discarded destination credentials cannot be restored")
end
