defmodule Vxpipe.Calls.Tenant do
  @moduledoc "A tenant identity independent from persistence primary keys."

  @enforce_keys [:key, :name, :inserted_at]
  defstruct @enforce_keys ++ [timezone: "UTC", onboarding_pending: false]

  @type t :: %__MODULE__{
          key: String.t(),
          name: String.t(),
          onboarding_pending: boolean(),
          timezone: String.t(),
          inserted_at: DateTime.t()
        }
  def normalize_name(name) when is_binary(name) do
    trimmed = String.trim(name)

    if String.valid?(trimmed) and String.length(trimmed) in 3..256 and
         not String.contains?(trimmed, <<0>>),
       do: {:ok, trimmed},
       else: {:error, :invalid_tenant_name}
  end

  def normalize_name(_), do: {:error, :invalid_tenant_name}
end
