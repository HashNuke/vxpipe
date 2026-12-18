defmodule Vxpipe.Calls.AsteriskAdmissionLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.TelephonyAdmissions
  @moduletag :laws

  # Gateway authenticates the registration and Calls checks its service ID.
  # The repository scopes the resulting key to the authenticated tenant.
  laws "PBX callers cannot select another route with the reported To address" do
    law(pbx(account, reported),
      expects: TelephonyAdmissions.route_key(:asterisk, account, reported) === account,
      proof: ~LEAN"""
      simp [«pbx:ensures/2», Elixir.Vxpipe.Calls.TelephonyAdmissions.«route_key/3», Erlang.erlang.«=:=/2»]
      """
    )

    law(telnyx(),
      expects: TelephonyAdmissions.route_key(:telnyx, "application", "number") === "number"
    )

    law(twilio(),
      expects: TelephonyAdmissions.route_key(:twilio, "account", "number") === "number"
    )
  end
end
