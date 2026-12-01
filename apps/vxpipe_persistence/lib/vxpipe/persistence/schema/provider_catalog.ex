defmodule Vxpipe.Persistence.Schema.ProviderCatalog do
  use Ecto.Schema

  @primary_key {:key, :string, autogenerate: false}
  schema "provider_catalogs" do
    field(:format, :integer)
    field(:credential_id, :integer)
    field(:credential_version, :integer)
    field(:digest, :binary)
    field(:value, :binary)
    field(:checked_at, :utc_datetime_usec)
  end
end
