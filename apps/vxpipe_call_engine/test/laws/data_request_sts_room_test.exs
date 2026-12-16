defmodule Vxpipe.CallEngine.DataRequest.NativeRoomLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.DataEvents
  @moduletag :laws

  laws "only confirmed provider acceptance can be reported as started" do
    law(uncertain(), expects: DataEvents.completion({:error, :session_failed}) == :lost)
    law(confirmed(), expects: DataEvents.completion(:ok) == :started)
  end

  # Inputs abstract exact room, connection and activation identity, the
  # event ledger and the provider's outstanding caller, tool and audio work.
  laws "only the original idle speech allocation may submit fresh private input" do
    law(stale(), expects: DataEvents.admission(false, nil, true) == :stale)
    law(retired(), expects: DataEvents.admission(false, :started, false) == :stale)
    law(replay(), expects: DataEvents.admission(true, :started, true) == :started)
    law(lost(), expects: DataEvents.admission(true, :lost, true) == :lost)
    law(playing(), expects: DataEvents.admission(true, nil, false) == :deferred)
    law(admitted(), expects: DataEvents.admission(true, nil, true) == :submit)
  end
end
