defmodule Vxpipe.Persistence.Schema.DataDestination do
  use Ecto.Schema
  @primary_key {:id, Ecto.UUID, autogenerate: false}
  schema "data_destinations" do
    belongs_to(:tenant, Vxpipe.Persistence.Schema.Tenant)
    field(:url, :string, redact: true)
    field(:revision, :integer, default: 1)
    field(:fields, :map)
    field(:callback_digest, :binary, redact: true)
    field(:key_id, :string)
    field(:ciphertext, :binary, redact: true)
    field(:disabled_at, :utc_datetime_usec)
    timestamps(type: :utc_datetime_usec)
  end
end
