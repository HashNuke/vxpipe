defmodule Vxpipe.Persistence.Repo.Migrations.AddNoKeyPressedTerminalReason do
  use Ecto.Migration

  def up do
    drop(constraint(:calls, :calls_terminal_reason))

    create(
      constraint(:calls, :calls_terminal_reason,
        check:
          "terminal_reason IS NULL OR terminal_reason IN ('room_start_failed', 'session_start_failed', 'startup_unknown', 'api_hangup', 'no_key_pressed')"
      )
    )
  end

  def down do
    execute("UPDATE calls SET terminal_reason = NULL WHERE terminal_reason = 'no_key_pressed'")
    drop(constraint(:calls, :calls_terminal_reason))

    create(
      constraint(:calls, :calls_terminal_reason,
        check:
          "terminal_reason IS NULL OR terminal_reason IN ('room_start_failed', 'session_start_failed', 'startup_unknown', 'api_hangup')"
      )
    )
  end
end
