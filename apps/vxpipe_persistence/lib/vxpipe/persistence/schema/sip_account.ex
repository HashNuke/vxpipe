defmodule Vxpipe.Persistence.Schema.SIPAccount do
  use Ecto.Schema
  @derive {Inspect, only: [:public_id, :version]}
  schema "sip_accounts" do
    belongs_to(:tenant, Vxpipe.Persistence.Schema.Tenant)
    field(:public_id, Ecto.UUID)
    field(:version, :integer)
    field(:credential_revision, :integer, default: 0)
    field(:name, :string)
    field(:server, :string, redact: true)
    field(:port, :integer)
    field(:username, :string, redact: true)
    field(:auth, :string, redact: true)
    field(:extension, :string)
    field(:key_id, :string)
    field(:ciphertext, :binary, redact: true)
    timestamps(type: :utc_datetime_usec)
  end
end
