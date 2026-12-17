defmodule Vxpipe.Persistence.DataDestinationKeys do
  @moduledoc "Public verification settings and a one-time destination callback token."
  @derive {Inspect, only: []}
  @enforce_keys [:id, :public_keys, :version, :callback_token]
  defstruct @enforce_keys

  def issue(id, verification) do
    %__MODULE__{
      id: id,
      public_keys: verification.public_keys,
      version: verification.version,
      callback_token: "vxd_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    }
  end
end
