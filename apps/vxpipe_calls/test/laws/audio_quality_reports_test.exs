defmodule Vxpipe.Calls.AudioQualityReportsLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.AudioQualityReports
  @moduletag :laws

  # Database state and UTC heartbeat expiry are boolean inputs. These laws
  # check extra incompleteness independently of the observer's own gap flag.
  laws "missing final delivery prevents a complete archive" do
    law(ended(), expects: AudioQualityReports.incomplete?(false, true, false))
    law(lost(), expects: AudioQualityReports.incomplete?(false, false, true))
    law(live(), expects: not AudioQualityReports.incomplete?(false, false, false))
    law(done(), expects: not AudioQualityReports.incomplete?(true, true, true))
  end
end
