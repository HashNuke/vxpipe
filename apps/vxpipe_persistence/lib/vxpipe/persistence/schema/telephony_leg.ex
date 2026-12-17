defmodule Vxpipe.Persistence.Schema.TelephonyLeg do
  use Ecto.Schema
  import Ecto.Changeset

  alias Vxpipe.Persistence.Schema.{Call, Tenant}

  schema "telephony_legs" do
    field(:provider, :string)
    field(:connection_type, :string)
    field(:remote_attempt_id, :string)
    field(:service, :string)
    field(:service_id, Ecto.UUID)
    field(:provider_event_id, :string)
    field(:provider_connection_id, :string)
    field(:provider_call_control_id, :string)
    field(:provider_call_leg_id, :string)
    field(:provider_call_session_id, :string)
    field(:participant_ref, :string)
    field(:participant_id, :string)
    field(:state, :string)
    field(:accepted_at, :utc_datetime_usec)
    field(:incarnation_id, :string)
    field(:recovery, :map, default: %{})

    belongs_to(:tenant, Tenant)
    belongs_to(:call, Call)

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(leg, attributes) do
    leg
    |> cast(attributes, [
      :connection_type,
      :remote_attempt_id,
      :provider,
      :service,
      :service_id,
      :provider_event_id,
      :provider_connection_id,
      :provider_call_control_id,
      :provider_call_leg_id,
      :provider_call_session_id,
      :participant_ref,
      :participant_id,
      :state,
      :accepted_at,
      :incarnation_id,
      :tenant_id,
      :call_id
    ])
    |> validate_required([
      :provider,
      :service,
      :service_id,
      :provider_connection_id,
      :participant_ref,
      :participant_id,
      :state,
      :accepted_at,
      :tenant_id,
      :call_id
    ])
    |> validate_identity()
    |> unique_constraint(:remote_attempt_id, name: :telephony_direct_attempt_index)
    |> validate_inclusion(:provider, ["telnyx", "twilio", "asterisk"])
    |> validate_inclusion(:state, ["admitting", "active", "ended"])
    |> validate_lengths()
    |> foreign_key_constraint(:tenant_id)
    |> foreign_key_constraint(:call_id)
    |> unique_constraint(:provider_event_id, name: :telephony_legs_telnyx_application_event_index)
    |> unique_constraint(:provider_call_leg_id,
      name: :telephony_legs_telnyx_application_leg_index
    )
    |> unique_constraint(:provider_event_id,
      name: :telephony_legs_tenant_service_event_index
    )
    |> unique_constraint(:provider_call_leg_id,
      name: :telephony_legs_tenant_service_leg_index
    )
  end

  def activate_changeset(leg, incarnation_id) do
    change(leg, state: "active", incarnation_id: incarnation_id)
  end

  def end_changeset(leg) do
    change(leg, state: "ended")
  end

  defp validate_identity(changeset) do
    if get_field(changeset, :connection_type) do
      validate_required(changeset, [:remote_attempt_id])
    else
      validate_required(changeset, [
        :provider_event_id,
        :provider_call_control_id,
        :provider_call_leg_id
      ])
    end
  end

  defp validate_lengths(changeset) do
    Enum.reduce(
      [
        :service,
        :connection_type,
        :remote_attempt_id,
        :provider_event_id,
        :provider_connection_id,
        :provider_call_control_id,
        :provider_call_leg_id,
        :provider_call_session_id,
        :participant_ref,
        :participant_id,
        :incarnation_id
      ],
      changeset,
      &validate_length(&2, &1, min: 1, max: 128)
    )
  end
end
