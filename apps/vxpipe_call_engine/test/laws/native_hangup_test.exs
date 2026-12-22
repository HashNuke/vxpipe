defmodule Vxpipe.CallEngine.NativeHangupTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.CallEngine.RoomAuthority.EndCall

  # Native output retires after provider generation and local playback or a fence.
  # The room checks identity and authorization separately.
  laws "only unfinished speech delays an authorized native hangup" do
    law(retired(sequence), expects: not EndCall.protected_turn?(nil, sequence))

    law(active(),
      expects: EndCall.protected_turn?(%{source_sequence: 1}, 1)
    )

    law(active_later(), expects: EndCall.protected_turn?(%{source_sequence: 2}, 2))
    law(reused(), expects: not EndCall.protected_turn?(%{source_sequence: 2}, 1))
  end
end
