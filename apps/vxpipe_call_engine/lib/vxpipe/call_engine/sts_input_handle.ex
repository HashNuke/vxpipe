defmodule Vxpipe.CallEngine.STSInputHandle do
  @moduledoc "Private, connection-bound lookup for an asynchronously prepared STS input."

  alias Vxpipe.CallEngine.Media.STSIngress

  @enforce_keys [:identity, :connection]
  defstruct @enforce_keys
  @type t :: %__MODULE__{identity: map(), connection: pid()}

  def new(command, connection) do
    %__MODULE__{
      identity:
        Map.take(command, [:tenant_id, :room_id, :incarnation_id, :participant_id, :connection_id]),
      connection: connection
    }
  end

  def address(%__MODULE__{} = handle),
    do: {:via, Registry, {Vxpipe.CallEngine.RoomRegistry, {__MODULE__, handle}}}

  # The room owns this binding for the lifetime of the attachment. A transfer
  # can therefore select its already-prepared ingress in one registry update.
  def select(%__MODULE__{} = handle, ingress) when is_pid(ingress) do
    key = {__MODULE__, handle}

    case Registry.update_value(Vxpipe.CallEngine.RoomRegistry, key, fn _old -> ingress end) do
      {^ingress, _old} ->
        :ok

      :error ->
        case Registry.register(Vxpipe.CallEngine.RoomRegistry, key, ingress) do
          {:ok, _partition} -> :ok
          {:error, _reason} -> {:error, :attachment_unavailable}
        end
    end
  end

  def retire(%__MODULE__{} = handle, ingress) do
    Registry.unregister_match(Vxpipe.CallEngine.RoomRegistry, {__MODULE__, handle}, ingress)
  end

  defp selected(handle) do
    case Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {__MODULE__, handle}) do
      [{_owner, ingress}] when is_pid(ingress) -> ingress
      [{ingress, nil}] -> ingress
      [] -> nil
    end
  end

  def configuration(%__MODULE__{} = handle) do
    with ingress when is_pid(ingress) <- selected(handle),
         {:ok, format} <- STSIngress.media_format(ingress) do
      {:ok, %{ingress: ingress, format: format}}
    else
      _missing -> {:error, :speech_to_speech_unavailable}
    end
  end

  def push(%__MODULE__{connection: connection} = handle, frame) when connection == self() do
    case selected(handle) do
      nil -> {:error, :speech_to_speech_unavailable}
      ingress -> push_selected(ingress, frame)
    end
  end

  def push(%__MODULE__{}, _frame), do: {:error, :wrong_connection}

  defp push_selected(ingress, frame) do
    case STSIngress.push(ingress, frame) do
      {:error, :unavailable} -> {:error, :speech_to_speech_unavailable}
      result -> result
    end
  end
end
