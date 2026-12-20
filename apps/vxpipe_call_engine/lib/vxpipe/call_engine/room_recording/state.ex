defmodule Vxpipe.CallEngine.RoomRecording.State do
  @moduledoc false

  @enforce_keys [
    :configuration,
    :mixer_monitor,
    :streams,
    :accepted_chunks,
    :rejected_chunks
  ]
  defstruct @enforce_keys ++
              [
                finished?: false,
                readiness_resource: nil,
                prepared_interval: nil,
                format: nil,
                policy: nil,
                pending_policy: nil
              ]

  @type t :: %__MODULE__{
          configuration: Vxpipe.CallEngine.RoomRecording.Configuration.t(),
          finished?: boolean(),
          mixer_monitor: reference(),
          streams: %{
            optional(String.t()) => Vxpipe.CallEngine.RoomRecording.SubscriptionState.t()
          },
          accepted_chunks: non_neg_integer(),
          rejected_chunks: non_neg_integer()
        }
end
