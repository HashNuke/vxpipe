defmodule Vxpipe.Console.ConnectionPickerTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  @moduletag :laws

  # Model selectable options for a participant, independent of flow direction.
  # A phone denotes a configured carrier. React tests cover the actual lookup
  # mapping, disabled rows, confirmation dialogs and saved document.
  def selectable?(role, option, inventory) do
    option == :phone or (option == :web and role != :callee) or
      (option == :asterisk and inventory == :present and role != :callee)
  end

  laws "only the Asterisk option depends on its inventory" do
    law(carrier(role, inventory), expects: selectable?(role, :phone, inventory))
    law(incoming(inventory), expects: selectable?(:incoming, :web, inventory))
    law(transfer(inventory), expects: selectable?(:transfer, :web, inventory))
    law(missing(role), expects: not selectable?(role, :asterisk, :omitted))
    law(empty(role), expects: not selectable?(role, :asterisk, :empty))
    law(sip_entry(), expects: selectable?(:incoming, :asterisk, :present))
    law(sip_transfer(), expects: selectable?(:transfer, :asterisk, :present))
  end

  laws "an outgoing callee can only use phone carriers" do
    law(no_web(inventory), expects: not selectable?(:callee, :web, inventory))
    law(no_pbx(), expects: not selectable?(:callee, :asterisk, :present))
  end
end
