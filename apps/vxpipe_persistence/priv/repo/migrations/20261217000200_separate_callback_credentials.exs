defmodule Vxpipe.Persistence.Repo.Migrations.SeparateCallbackCredentials do
  use Ecto.Migration

  def up do
    drop(constraint(:data_destinations, :active_destination_keys))

    # Old encrypted HMAC envelopes can stay in place during upgrade. A new
    # endpoint needs only a digest. The signer never reads a legacy envelope.
    create(
      constraint(:data_destinations, :active_destination_callback,
        check: """
        (disabled_at IS NULL AND callback_digest IS NOT NULL AND ((ciphertext IS NULL) = (key_id IS NULL)))
        OR (disabled_at IS NOT NULL AND callback_digest IS NULL AND ciphertext IS NULL AND key_id IS NULL)
        """
      )
    )
  end

  def down do
    drop(constraint(:data_destinations, :active_destination_callback))

    # Refuse rollback with active v2a-only destinations. There is no shared
    # secret that can be reconstructed for them.
    create(
      constraint(:data_destinations, :active_destination_keys,
        check: """
        (disabled_at IS NULL AND callback_digest IS NOT NULL AND ciphertext IS NOT NULL AND key_id IS NOT NULL)
        OR (disabled_at IS NOT NULL AND callback_digest IS NULL AND ciphertext IS NULL AND key_id IS NULL)
        """
      )
    )
  end
end
