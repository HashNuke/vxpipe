defmodule Vxpipe.CallEngine.DataRequest.NativeRoomLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.DataEvents
  alias Vxpipe.CallEngine.DataRequest.Notice
  @moduletag :laws

  laws "only a newly started explicit retry can acquire native playout" do
    law(legacy_notice(), expects: not Notice.scheduled?(%{}))
    law(regular_notice(), expects: not Notice.scheduled?(%{retry_scheduled?: false}))
    law(retry_notice(), expects: Notice.scheduled?(%{retry_scheduled?: true}))
    law(fresh(), expects: DataEvents.track_retry?(nil, :started, true))
    law(released(), expects: not DataEvents.track_retry?(:started, :started, true))
    law(unaccepted(), expects: not DataEvents.track_retry?(nil, :deferred, true))
    law(ordinary_status(), expects: not DataEvents.track_retry?(nil, :started, false))
  end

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
