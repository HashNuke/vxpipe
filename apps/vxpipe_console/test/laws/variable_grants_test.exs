defmodule Vxpipe.Console.VariableGrantsLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Console.ApiKeyController
  @moduletag :laws

  # Delegation includes access_keys.write and calls.write for this tenant.
  # Session and grants tests cover their independent enforcement at write time.
  laws "only delegable tenant call keys can expose field controls" do
    law(calls(), expects: ApiKeyController.variable_access?("calls", true))
    law(full(), expects: ApiKeyController.variable_access?("full", true))
    law(platform(), expects: not ApiKeyController.variable_access?("platform", true))
    law(admin(), expects: not ApiKeyController.variable_access?("legacy_admin", true))
    law(denied(kind), expects: not ApiKeyController.variable_access?(kind, false))
  end
end
