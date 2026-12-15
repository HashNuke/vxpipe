defmodule Vxpipe.Console.PhoneSelectionLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  @moduletag :laws

  # Model a change within one Telnyx account. The selected E.164 number is
  # fixed. A match is a fresh row for that number from the chosen service.
  # The React tests exercise request cancellation, pagination and form state.
  def selectable?(inventory, role) do
    inventory == :available or (inventory == :assigned and role == :caller_id)
  end

  laws "retaining a number while changing the Telnyx connection" do
    law(keep_incoming(), expects: selectable?(:available, :incoming))
    law(keep_caller_id(), expects: selectable?(:available, :caller_id))
    law(assigned_caller_id(), expects: selectable?(:assigned, :caller_id))
    law(reject_assigned(), expects: not selectable?(:assigned, :incoming))
    law(reject_other_number(role), expects: not selectable?(:missing, role))
    law(reject_old_inventory(role), expects: not selectable?(:pending, role))
  end
end
