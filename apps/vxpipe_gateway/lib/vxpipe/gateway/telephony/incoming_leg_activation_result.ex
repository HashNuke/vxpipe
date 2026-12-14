defmodule Vxpipe.Gateway.Telephony.IncomingLegActivationResult do
  @moduledoc false

  alias Vxpipe.CallEngine.Telephony.Submission
  alias Vxpipe.Gateway.Telephony.{ConfiguredService, LegUsage, MediaBinding}

  @derive {Inspect, only: [:binding, :submission]}
  @enforce_keys [:binding, :media_url, :submission]
  defstruct @enforce_keys ++ [usage: nil, service: nil]

  @type t :: %__MODULE__{
          binding: MediaBinding.t(),
          media_url: String.t() | nil,
          submission: Submission.t(),
          usage: LegUsage.t() | nil,
          service: ConfiguredService.t() | nil
        }

  def prepared(%Vxpipe.Gateway.Telephony.IncomingLegActivationContext{} = prepared) do
    %__MODULE__{
      binding: prepared.binding,
      media_url: prepared.media_url,
      service: prepared.service,
      usage: prepared.usage,
      submission: %Submission{
        status: :unknown,
        provider_call_control_id: prepared.binding.provider_call_control_id
      }
    }
  end

  def prepared(custom), do: custom

  def identify_submission(usage, %__MODULE__{submission: submission}),
    do: LegUsage.identify(usage, submission)

  def identify_submission(usage, _custom), do: usage

  def activation_result(%__MODULE__{media_url: media_url}),
    do: {:ok, media_url}

  def activation_result(_custom_activation), do: :ok
end
