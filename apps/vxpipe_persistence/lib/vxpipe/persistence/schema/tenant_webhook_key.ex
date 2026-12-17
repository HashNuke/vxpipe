defmodule Vxpipe.Persistence.Schema.TenantWebhookKey do
  use Ecto.Schema
  @primary_key false
  schema "tenant_webhook_keys" do
    belongs_to(:tenant, Vxpipe.Persistence.Schema.Tenant, primary_key: true)
    field(:version, :integer)
    field(:public_keys, {:array, :string})
    field(:key_id, :string)
    field(:ciphertext, :binary, redact: true)
    timestamps(type: :utc_datetime_usec)
  end
end
