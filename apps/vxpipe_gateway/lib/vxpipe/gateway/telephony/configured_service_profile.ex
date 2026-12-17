defmodule Vxpipe.Gateway.Telephony.ConfiguredServiceProfile do
  @moduledoc false

  alias Vxpipe.Providers.TelephonyConnection

  @derive {Inspect, only: [:provider, :provider_connection_id, :adapter]}
  @enforce_keys [
    :provider,
    :provider_connection_id,
    :adapter,
    :adapter_options,
    :verifier_options
  ]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          provider: :telnyx | :twilio | :asterisk,
          provider_connection_id: String.t(),
          adapter: module(),
          adapter_options: keyword(),
          verifier_options: keyword()
        }

  def new(options) do
    provider = Keyword.fetch!(options, :provider)
    type = Keyword.fetch!(options, :connection_type)
    required = Keyword.fetch!(options, :required_capabilities)

    features =
      if options[:answering_machine_detection] == :detect,
        do: [:detection | required],
        else: required

    with {:ok, connection} <- TelephonyConnection.resolve(provider, type, features),
         {:ok, %__MODULE__{provider: ^provider} = profile} <- connection.profile.new(options) do
      {:ok, profile, connection}
    end
  end
end
