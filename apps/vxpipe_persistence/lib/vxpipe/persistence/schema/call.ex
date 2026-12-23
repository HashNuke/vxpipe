defmodule Vxpipe.Persistence.Schema.Call do
  use Ecto.Schema
  import Ecto.Changeset

  alias Vxpipe.Persistence.Schema.{
    Admission,
    CallArtifact,
    CallDetailsPublication,
    FlowRevision,
    JoinToken,
    TelephonyLeg,
    Tenant,
    VariableSnapshot
  }

  @derive {Inspect,
           except: [
             :initial_variables,
             :resolved_plan,
             :idempotency_key,
             :idempotency_digest,
             :to_number,
             :from_number,
             :incoming_from,
             :incoming_to,
             :caller_id_number,
             :caller_id_name,
             :caller_sip_uri
           ]}

  schema "calls" do
    field(:public_id, Ecto.UUID)
    field(:participant_routes, :map)
    field(:entry_caller, :string)
    field(:entry_receiver, :string)
    field(:initial_variables, :map)
    field(:resolved_plan, :binary)
    field(:plan_digest, :binary)

    field(:outgoing_outcome, Ecto.Enum,
      values: [:answered, :no_answer, :busy, :rejected, :failed, :machine, :unknown]
    )

    field(:idempotency_key, :string)
    field(:dial_submitted_at, :utc_datetime_usec)
    field(:answered_at, :utc_datetime_usec)
    field(:dial_ended_at, :utc_datetime_usec)
    field(:idempotency_digest, :binary)
    field(:to_number, :string)
    field(:from_number, :string)
    field(:incoming_from, :string)
    field(:incoming_to, :string)
    field(:local_account_name, :string)
    field(:local_extension, :string)
    field(:caller_id_number, :string)
    field(:caller_id_name, :string)
    field(:caller_sip_uri, :string)

    field(:state, Ecto.Enum, values: [:prepared, :admitting, :running, :ended, :failed])

    field(:room_id, Ecto.UUID)
    field(:created_at, :utc_datetime_usec)
    field(:started_at, :utc_datetime_usec)
    field(:ended_at, :utc_datetime_usec)
    field(:hangup_requested_at, :utc_datetime_usec)
    field(:incarnation_id, :string)
    field(:incarnation_binding_verified, :boolean, default: false)
    field(:gateway_cleanup_required, :boolean, default: false)
    field(:gateway_cleanup_completed_at, :utc_datetime_usec)

    field(:terminal_reason, Ecto.Enum,
      values: [
        :room_start_failed,
        :session_start_failed,
        :startup_unknown,
        :api_hangup,
        :agent_hangup,
        :remote_hangup,
        :maximum_duration_reached,
        :no_key_pressed
      ]
    )

    belongs_to(:tenant, Tenant)
    belongs_to(:flow_revision, FlowRevision)
    has_many(:join_tokens, JoinToken)
    has_many(:admissions, Admission)
    has_many(:telephony_legs, TelephonyLeg)
    has_many(:variable_snapshots, VariableSnapshot)
    has_many(:artifacts, CallArtifact)
    has_many(:details_publications, CallDetailsPublication)
    belongs_to(:latest_variables_snapshot, VariableSnapshot)
    belongs_to(:latest_details_publication, CallDetailsPublication)

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(call, attributes) do
    call
    |> cast(attributes, [
      :public_id,
      :participant_routes,
      :entry_caller,
      :entry_receiver,
      :initial_variables,
      :resolved_plan,
      :plan_digest,
      :outgoing_outcome,
      :dial_submitted_at,
      :answered_at,
      :dial_ended_at,
      :idempotency_key,
      :idempotency_digest,
      :to_number,
      :from_number,
      :incoming_from,
      :incoming_to,
      :caller_id_number,
      :caller_id_name,
      :caller_sip_uri,
      :state,
      :room_id,
      :created_at,
      :started_at,
      :ended_at,
      :hangup_requested_at,
      :incarnation_id,
      :terminal_reason,
      :tenant_id,
      :flow_revision_id
    ])
    |> validate_required([
      :public_id,
      :participant_routes,
      :entry_caller,
      :entry_receiver,
      :initial_variables,
      :resolved_plan,
      :plan_digest,
      :state,
      :room_id,
      :created_at,
      :tenant_id,
      :flow_revision_id
    ])
    |> validate_length(:entry_caller, min: 1, max: 128)
    |> validate_length(:entry_receiver, min: 1, max: 128)
    |> validate_length(:incoming_from, min: 1, max: 128)
    |> validate_length(:incoming_to, min: 1, max: 128)
    |> validate_format(:caller_id_number, ~r/\A\+[1-9][0-9]{1,14}\z/)
    |> validate_length(:caller_id_name, min: 1, max: 128)
    |> validate_length(:caller_sip_uri, min: 1, max: 512)
    |> validate_binary_size(:plan_digest, 32)
    |> validate_binary_size(:idempotency_digest, 32)
    |> check_constraint(:outgoing_outcome, name: :calls_outgoing_outcome)
    |> check_constraint(:idempotency_digest, name: :calls_idempotency_digest)
    |> check_constraint(:to_number, name: :calls_outgoing_numbers)
    |> unique_constraint(:idempotency_key, name: :calls_tenant_idempotency_key_index)
    |> foreign_key_constraint(:tenant_id)
    |> foreign_key_constraint(:flow_revision_id)
    |> unique_constraint(:public_id)
  end

  def state_changeset(call, state) do
    call
    |> change(state: state)
    |> check_constraint(:state, name: :calls_state)
  end

  def start_changeset(call, incarnation_id, started_at) do
    call
    |> change(
      state: :running,
      incarnation_id: incarnation_id,
      started_at: started_at,
      terminal_reason: nil
    )
    |> check_constraint(:state, name: :calls_state)
  end

  def failure_changeset(call, reason, failed_at) do
    call
    |> change(state: :failed, terminal_reason: reason, ended_at: failed_at)
    |> check_constraint(:state, name: :calls_state)
    |> check_constraint(:terminal_reason, name: :calls_terminal_reason)
  end

  def cleanup_completion_changeset(call, %DateTime{microsecond: {value, _}} = time) do
    call
    |> change(gateway_cleanup_completed_at: %{time | microsecond: {value, 6}})
    |> check_constraint(:gateway_cleanup_completed_at, name: :calls_gateway_cleanup_completion)
  end

  def cleanup_cancellation_changeset(call, reason \\ :api_hangup) do
    call
    |> change(
      state: :ended,
      ended_at: call.gateway_cleanup_completed_at,
      terminal_reason: reason
    )
    |> check_constraint(:state, name: :calls_state)
    |> check_constraint(:terminal_reason, name: :calls_terminal_reason)
  end

  def end_changeset(call, ended_at, reason \\ nil)
      when reason in [
             nil,
             :api_hangup,
             :no_key_pressed,
             :agent_hangup,
             :remote_hangup,
             :maximum_duration_reached
           ] do
    call
    |> change(state: :ended, terminal_reason: reason, ended_at: ended_at)
    |> check_constraint(:state, name: :calls_state)
    |> check_constraint(:terminal_reason, name: :calls_terminal_reason)
  end

  def hangup_changeset(call, requested_at, prepared_unclaimed?) do
    attrs =
      if prepared_unclaimed?,
        do: [
          hangup_requested_at: requested_at,
          state: :ended,
          ended_at: requested_at,
          terminal_reason: :api_hangup
        ],
        else: [hangup_requested_at: requested_at]

    call
    |> change(attrs)
    |> check_constraint(:state, name: :calls_state)
    |> check_constraint(:terminal_reason, name: :calls_terminal_reason)
  end

  def latest_variables_snapshot_changeset(call, snapshot_id) do
    change(call, latest_variables_snapshot_id: snapshot_id)
  end

  def latest_details_publication_changeset(call, publication_id) do
    change(call, latest_details_publication_id: publication_id)
  end

  defp validate_binary_size(changeset, field, expected_size) do
    validate_change(changeset, field, fn ^field, value ->
      if is_binary(value) and byte_size(value) == expected_size,
        do: [],
        else: [{field, "must contain exactly #{expected_size} bytes"}]
    end)
  end
end
