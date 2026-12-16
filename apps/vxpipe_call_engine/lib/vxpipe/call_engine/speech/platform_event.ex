defmodule Vxpipe.CallEngine.Speech.PlatformEvent do
  @moduledoc "Private data request input for native speech sessions."
  alias Vxpipe.AgentRuntime.{DataRequestInput, Input}

  @derive {Inspect, only: [:event]}
  @enforce_keys [:event, :content, :outcome]
  defstruct @enforce_keys
  @type t :: %__MODULE__{}

  @events %{
    "call_variables_updated" => :call_variables_updated,
    "data_request_status" => :data_request_status
  }

  def new(%Input{origin: :engine, content: content})
      when is_binary(content) and byte_size(content) <= 65_536 do
    with {:ok,
          %{
            "type" => "platform_event",
            "agent_mode" => "listener",
            "event" => name,
            "data" => data
          } = envelope} <- JSON.decode(content),
         true <- map_size(envelope) == 4,
         {:ok, event} <- Map.fetch(@events, name),
         true <- DataRequestInput.valid?(event, data) do
      {:ok,
       %__MODULE__{
         event: event,
         content: JSON.encode!(envelope),
         outcome: Map.get(data, "outcome", data["success"])
       }}
    else
      _ -> {:error, :invalid_platform_event}
    end
  end

  def new(_), do: {:error, :invalid_platform_event}

  # Deterministic local speech providers acknowledge the outcome without
  # echoing any variable values into the caller's transcript or audio.
  def local_reply(%__MODULE__{outcome: true}), do: "DATA READY"
  def local_reply(%__MODULE__{outcome: "timeout"}), do: "TIMEOUT"
  def local_reply(%__MODULE__{outcome: false}), do: "REJECTED"
  def local_reply(%__MODULE__{outcome: "delivery_failed"}), do: "FAILED"
  def local_reply(%__MODULE__{outcome: "invalidated"}), do: "INVALID"
  def local_reply(%__MODULE__{outcome: "retry"}), do: "RETRY"
  def local_reply(%__MODULE__{outcome: nil}), do: "UPDATED"
end
