defmodule Vxpipe.Persistence.Repo.Migrations.PreserveRoomEndReasons do
  use Ecto.Migration

  def up do
    drop(constraint(:calls, :calls_terminal_reason))

    create(
      constraint(:calls, :calls_terminal_reason,
        check:
          "terminal_reason IS NULL OR terminal_reason IN ('room_start_failed', 'session_start_failed', 'startup_unknown', 'api_hangup', 'no_key_pressed', 'remote_hangup', 'agent_hangup', 'maximum_duration_reached')"
      )
    )
  end

  def down do
    execute(
      "UPDATE calls SET terminal_reason = NULL WHERE terminal_reason IN ('remote_hangup', 'agent_hangup', 'maximum_duration_reached')"
    )

    drop(constraint(:calls, :calls_terminal_reason))

    create(
      constraint(:calls, :calls_terminal_reason,
        check:
          "terminal_reason IS NULL OR terminal_reason IN ('room_start_failed', 'session_start_failed', 'startup_unknown', 'api_hangup', 'no_key_pressed')"
      )
    )
  end
end
