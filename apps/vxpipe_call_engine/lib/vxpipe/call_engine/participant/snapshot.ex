defmodule Vxpipe.CallEngine.Participant.Snapshot do
  @moduledoc """
  The public state of one participant admitted to a room incarnation.
  """

  alias Vxpipe.CallEngine.Command.JoinParticipant

  @enforce_keys [
    :tenant_id,
    :room_id,
    :incarnation_id,
    :participant_id,
    :role,
    :state,
    :created_by_actor_id,
    :created_by_command_id
  ]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          tenant_id: String.t(),
          room_id: String.t(),
          incarnation_id: String.t(),
          participant_id: String.t(),
          role: :agent | :human | :monitor | :entry,
          state: :joined,
          created_by_actor_id: String.t(),
          created_by_command_id: String.t()
        }

  @spec from_join(JoinParticipant.t(), String.t()) :: t()
  def from_join(%JoinParticipant{} = command, incarnation_id) do
    %__MODULE__{
      tenant_id: command.tenant_id,
      room_id: command.room_id,
      incarnation_id: incarnation_id,
      participant_id: command.participant_id,
      role: command.role,
      state: :joined,
      created_by_actor_id: command.actor_id,
      created_by_command_id: command.id
    }
  end

  @spec to_public(t()) :: map()
  def to_public(%__MODULE__{} = snapshot) do
    %{
      "tenant_id" => snapshot.tenant_id,
      "room_id" => snapshot.room_id,
      "incarnation_id" => snapshot.incarnation_id,
      "participant_id" => snapshot.participant_id,
      "role" => Atom.to_string(snapshot.role),
      "state" => Atom.to_string(snapshot.state),
      "created_by_actor_id" => snapshot.created_by_actor_id,
      "created_by_command_id" => snapshot.created_by_command_id
    }
  end
end
