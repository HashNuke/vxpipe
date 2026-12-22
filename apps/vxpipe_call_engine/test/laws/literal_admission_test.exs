defmodule Vxpipe.CallEngine.LiteralAdmissionTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.CallEngine.Guardrails.Participant

  # Only after a passed after-turn decision. Audio routing remains enforced downstream.
  laws "a transcript route controls history independently of cleared speech" do
    law(closed(), expects: Participant.literal_access(false, true) == :deny)
    law(private(), expects: Participant.literal_access(true, false) == :speak_only)
    law(allowed(), expects: Participant.literal_access(true, true) == :remember)
  end
end
