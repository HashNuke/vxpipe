defmodule Vxpipe.CallEngine.Command.KeypadInput do
  @moduledoc "One provider keypad event attributed to a participant in an exact room incarnation."

  @enforce_keys [:tenant_id, :room_id, :incarnation_id, :participant_id, :key, :source, :event_id]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          tenant_id: String.t(),
          room_id: String.t(),
          incarnation_id: String.t(),
          participant_id: String.t(),
          key: String.t(),
          source: :media_stream,
          event_id: String.t()
        }

  @max_event_id_bytes Vxpipe.CallEngine.Tool.InvocationSubmission.maximum_invocation_id_bytes()

  def new(tenant, room, incarnation, participant, key, %{source: :media_stream, event_id: id})
      when key in ~w(0 1 2 3 4 5 6 7 8 9 * #) and is_binary(id) and
             byte_size(id) in 1..@max_event_id_bytes do
    if Enum.all?([tenant, room, incarnation, participant], &identifier?/1) and
         String.valid?(id) and String.trim(id) != "" and not String.contains?(id, <<0>>) do
      {:ok,
       %__MODULE__{
         tenant_id: tenant,
         room_id: room,
         incarnation_id: incarnation,
         participant_id: participant,
         key: key,
         source: :media_stream,
         event_id: id
       }}
    else
      {:error, :invalid_keypad_input}
    end
  end

  def new(_, _, _, _, _, _), do: {:error, :invalid_keypad_input}

  defp identifier?(id), do: is_binary(id) and byte_size(id) in 1..128 and String.trim(id) != ""
end
