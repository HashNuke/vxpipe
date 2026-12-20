defmodule Vxpipe.CallEngine.DataRequest.RetryLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.CallEngine.DataRequest.Lifecycle
  alias Vxpipe.CallEngine.RoomAuthority.DataRetry
  alias Vxpipe.CallEngine.RoomAuthority.SpeechToSpeech.Tools
  @moduletag :laws

  laws "both the originating native turn and the room must permit a tool" do
    law(ordinary(), expects: Tools.authorize_reply(nil, nil) == :ok)
    law(pending(), expects: Tools.authorize_reply(:pending, nil) == {:error, :unauthorized})
    law(stale_proposal(), expects: Tools.authorize_reply(nil, :notice) == {:error, :unauthorized})
    law(active(), expects: Tools.authorize_reply(:pending, :notice) == {:error, :unauthorized})
  end

  # The writer checks attempt identity, expiry and the room's single-use
  # event before admission. The room supplies the playout observations.
  laws "only a live timeout with budget can schedule an automatic retry" do
    law(timeout(), expects: Lifecycle.eligible?(:automatic, :timeout, true, true, true))
    law(exhausted(), expects: not Lifecycle.eligible?(:automatic, :timeout, true, true, false))
    law(edited(), expects: not Lifecycle.eligible?(:automatic, :timeout, false, true, true))
    law(moved(), expects: not Lifecycle.eligible?(:automatic, :timeout, true, false, true))

    law(failed(),
      expects: not Lifecycle.eligible?(:automatic, :delivery_failed, true, true, true)
    )

    law(legacy(), expects: not Lifecycle.eligible?(:agent, :timeout, true, true, true))
  end

  laws "only the room can spend an automatic retry" do
    law(start(), expects: Lifecycle.authorized?(:automatic, true, false))
    law(poll(), expects: not Lifecycle.authorized?(:automatic, false, false))
    law(automatic(), expects: Lifecycle.authorized?(:automatic, false, true))
    law(manual(), expects: Lifecycle.authorized?(:agent, false, false))
  end

  laws "the notice must have played in full" do
    law(played(), expects: DataRetry.complete?(true, false, false))
    law(silent(incomplete, retired), expects: not DataRetry.complete?(false, incomplete, retired))
    law(discarded(retired), expects: not DataRetry.complete?(true, true, retired))
    law(interrupted(), expects: not DataRetry.complete?(true, false, true))
  end
end
