defmodule Vxpipe.CallEngine.ContextTTSCreditTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.CallEngine.Speech.ContextTTSSession
  @moduletag :laws

  # Negotiated mono linear16 formats. Real channel tests verify the byte stream,
  # final short chunk and provider acknowledgement after the last credit.
  laws "one credit targets half a second within whole-sample and byte bounds" do
    law(room(), expects: ContextTTSSession.credit_bytes(16_000) == 16_000)
    law(provider(), expects: ContextTTSSession.credit_bytes(24_000) == 24_000)
    law(odd_rate(), expects: ContextTTSSession.credit_bytes(11_025) == 11_024)
    law(minimum(), expects: ContextTTSSession.credit_bytes(1) == 2)
    law(high_rate(), expects: ContextTTSSession.credit_bytes(96_000) == 65_536)
  end
end
