defmodule Vxpipe.Console.CallReviewTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  @moduletag :laws

  # A snapshot can retain a speaking participant after the observer disconnects.
  def show_speaker?(speaking, reconnecting), do: speaking and not reconnecting

  laws "observer activity requires a current connection" do
    law(current(), expects: show_speaker?(true, false))
    law(stale(), expects: not show_speaker?(true, true))
    law(quiet(reconnecting), expects: not show_speaker?(false, reconnecting))
  end

  # Inputs model explicit coverage metadata, never a guess based on silence.
  def show_exclusions?(available, coverage), do: available and coverage == :exclusions

  laws "only a playable recording with proven exclusions gets the label" do
    law(excluded(), expects: show_exclusions?(true, :exclusions))
    law(unknown(), expects: not show_exclusions?(true, :unknown))
    law(complete(), expects: not show_exclusions?(true, :complete))
    law(loss(), expects: not show_exclusions?(true, :incomplete))
    law(unavailable(coverage), expects: not show_exclusions?(false, coverage))
  end

  # Coverage is the normalized recording field. History completeness is independent.
  # The React tests cover the combined button and the descriptions it opens.
  def warning_icon?(available, coverage, partial),
    do: partial or (available and coverage == :incomplete)

  laws "a history gap takes precedence over informational policy exclusions" do
    law(both(), expects: warning_icon?(true, :exclusions, true))
    law(history_only(), expects: warning_icon?(false, :unknown, true))
    law(exclusions_only(), expects: not warning_icon?(true, :exclusions, false))
    law(audio_loss(), expects: warning_icon?(true, :incomplete, false))
    law(no_warning(), expects: not warning_icon?(true, :complete, false))
  end

  # Membership already excludes the caller and accounts for call direction.
  def selectable?(member, transfer_only), do: member and not transfer_only
  def warn?(inbound_sip, recovery), do: inbound_sip and recovery

  laws "a transfer role cannot answer entry and recovery warnings require both inputs" do
    law(eligible(), expects: selectable?(true, false))
    law(transfer(), expects: not selectable?(true, true))
    law(missing(transfer_only), expects: not selectable?(false, transfer_only))
    law(unsupported(), expects: warn?(true, true))
    law(no_recovery(), expects: not warn?(true, false))
    law(other_service(recovery), expects: not warn?(false, recovery))
  end

  # Model the archive trigger and the allowlist after string decoding.
  alias Vxpipe.Console.CallInspectionKeypad

  laws "only known automatic entry failures get a specific label" do
    law(unknown_failure(), expects: not CallInspectionKeypad.show_failure?(true, false))
    law(ordinary(), expects: not CallInspectionKeypad.show_failure?(false, true))
    law(declined(), expects: CallInspectionKeypad.show_failure?(true, true))
  end
end
