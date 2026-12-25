defmodule Vxpipe.Calls.FlowRevision do
  @moduledoc "An immutable stored source revision and reusable validation metadata."

  alias Vxpipe.Calls.{ParticipantRoute, TelephonyRoute}

  @enforce_keys [
    :tenant_key,
    :flow_id,
    :revision,
    :schema_version,
    :flow_definition,
    :source_digest,
    :compiled_metadata,
    :validation_errors,
    :routes,
    :telephony_routes,
    :published_at,
    :inserted_at
  ]
  defstruct @enforce_keys ++ [publication: nil, validation_warnings: [], tenant_timezone: "UTC"]

  @type t :: %__MODULE__{
          tenant_key: String.t(),
          flow_id: String.t(),
          revision: pos_integer(),
          publication: map() | nil,
          schema_version: String.t(),
          flow_definition: map(),
          source_digest: String.t(),
          compiled_metadata: map(),
          validation_errors: [map()],
          validation_warnings: [map()],
          routes: [ParticipantRoute.t()],
          telephony_routes: [TelephonyRoute.t()],
          published_at: nil | DateTime.t(),
          inserted_at: DateTime.t(),
          tenant_timezone: String.t()
        }
end
