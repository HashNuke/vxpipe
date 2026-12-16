defmodule Vxpipe.AgentRuntime.CallerAdmissionLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.AgentRuntime.Session
  @moduletag :laws

  # Request construction validates origin. A denied or busy request never reaches admission.
  laws "only the observer of an accepted caller turn can learn its correlation" do
    law(caller(), expects: Session.observable?(:caller, true))
    law(private_feedback(), expects: not Session.observable?(:engine, true))
    law(no_recipient(), expects: not Session.observable?(:caller, false))
  end
end
