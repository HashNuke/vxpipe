defmodule Vxpipe.Providers.AsteriskConnectionTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Providers.TelephonyConnection

  test "Asterisk requires an explicit direct SIP profile without carrier fallbacks" do
    assert {:ok,
            %{
              profile: Vxpipe.Gateway.Telephony.SIP.Asterisk.Profile,
              type: :sip,
              transport: :direct
            }} =
             TelephonyConnection.stored("asterisk", "sip", [:keypad, :transfer])

    assert {:error, _} = TelephonyConnection.resolve(:asterisk, :sip, [:detection])

    for type <- [nil, "call_control", "media_streams"] do
      assert {:error, _} = TelephonyConnection.stored("asterisk", type, [])
    end
  end
end
