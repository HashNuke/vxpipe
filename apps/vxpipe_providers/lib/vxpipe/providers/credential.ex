defmodule Vxpipe.Providers.Credential do
  @moduledoc "Local shape validation for one provider's credential material."

  @callback auth_kind() :: String.t()
  @type preview_field :: %{
          field: String.t(),
          label: String.t(),
          display: :last_four | :masked
        }
  @callback preview_fields() :: [preview_field()]
  @callback setting_fields() :: [String.t()]
  @optional_callbacks setting_fields: 0

  @doc "Returns the fields that may be shown as editable, non-secret settings."
  def setting_fields(schema) do
    if Code.ensure_loaded?(schema) and function_exported?(schema, :setting_fields, 0),
      do: schema.setting_fields(),
      else: []
  end

  @callback validate(String.t(), map()) :: :ok | {:error, :invalid_provider_auth}
end
