defmodule Vxpipe.Persistence.DataDestinationKeys do
  @moduledoc "One-time credentials returned when creating or rotating a data destination."
  @derive {Inspect, only: []}
  @enforce_keys [:id, :signing_key, :callback_token]
  defstruct @enforce_keys

  def issue(id) do
    %__MODULE__{
      id: id,
      signing_key: "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32)),
      callback_token: "vxd_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    }
  end
end
