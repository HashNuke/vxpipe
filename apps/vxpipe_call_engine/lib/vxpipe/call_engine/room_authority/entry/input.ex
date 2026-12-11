defmodule Vxpipe.CallEngine.RoomAuthority.Entry.Input do
  @moduledoc false

  def opening_hold(%{entry_run: %{playback: %{phase: phase}}})
      when phase in [:preparing, :ready, :playing],
      do: {:ignored, :opening_playing}

  def opening_hold(_state), do: nil

  def menu_hold(%{entry_run: %{timer: timer}}) when not is_reference(timer),
    do: {:ignored, :no_matching_action}

  def menu_hold(_state), do: nil

  def suppress_speech?(state, signal),
    do: state.entry_run != nil and signal.kind not in [:connected, :failed]
end
