defmodule Vxpipe.Calls.OperatorApiKeyRepository do
  @moduledoc "Hash-only installation-key storage, separate from tenant API keys."

  @type key_record :: %{
          id: String.t(),
          digest: binary(),
          inserted_at: DateTime.t(),
          revoked_at: DateTime.t() | nil
        }
  @callback issue(term(), key_record(), :bootstrap | :replace) :: {:ok, key_record()} | {:error, atom()}
  @callback fetch(term(), binary()) :: {:ok, key_record()} | {:error, atom()}
  @callback revoke(term(), String.t(), DateTime.t()) :: {:ok, key_record()} | {:error, atom()}
end
