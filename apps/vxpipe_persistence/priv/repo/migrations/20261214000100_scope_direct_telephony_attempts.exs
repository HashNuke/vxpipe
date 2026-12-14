defmodule Vxpipe.Persistence.Repo.Migrations.ScopeDirectTelephonyAttempts do
  use Ecto.Migration

  def change do
    alter table(:telephony_legs) do
      add(:connection_type, :string)
      add(:remote_attempt_id, :string)

      for field <- [:provider_event_id, :provider_call_leg_id, :provider_call_control_id] do
        modify(field, :string, null: true, from: {:string, null: false})
      end
    end

    create(
      constraint(:telephony_legs, :telephony_attempt_identity,
        check: """
        (connection_type IS NULL AND remote_attempt_id IS NULL AND provider_event_id IS NOT NULL
         AND provider_call_leg_id IS NOT NULL AND provider_call_control_id IS NOT NULL)
        OR (connection_type IS NOT NULL AND remote_attempt_id IS NOT NULL AND service_id IS NOT NULL
            AND provider_event_id IS NULL AND provider_call_leg_id IS NULL)
        """
      )
    )

    create(
      unique_index(
        :telephony_legs,
        [:tenant_id, :service_id, :provider, :connection_type, :remote_attempt_id],
        where: "remote_attempt_id IS NOT NULL",
        name: :telephony_direct_attempt_index
      )
    )
  end
end
