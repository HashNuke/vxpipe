defmodule Vxpipe.Providers.AsteriskConnectionLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Providers.TelephonyConnection
  @moduletag :laws

  # The runtime profile test verifies the configured module and its capabilities.
  laws "a missing or carrier transport cannot activate a PBX registration" do
    law(direct(),
      expects: TelephonyConnection.connection_key("asterisk", "sip") === {:ok, :asterisk, "sip"}
    )

    law(missing(),
      expects:
        TelephonyConnection.connection_key("asterisk", nil) ===
          {:error, :unsupported_telephony_connection}
    )

    law(web(),
      expects:
        TelephonyConnection.connection_key("asterisk", "media_streams") ===
          {:error, :unsupported_telephony_connection}
    )
  end
end
