defmodule Vxpipe.Calls.SIPAccountsTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Calls.SIPAccounts
  @tenant "AAAAAAAAAAAAAAAA"

  test "unapproved servers, unsafe identities, bad versions and missing passwords fail before storage" do
    attrs = %{
      "name" => "Account",
      "username" => "library",
      "server" => "pbx.example.test",
      "port" => 5061,
      "password" => "fixture-marker"
    }

    assert {:error, :sip_server_not_allowed} = SIPAccounts.save(@tenant, attrs)
    opts = [sip_server_allowed?: fn _, _ -> true end]

    for changes <- [
          %{"username" => "bad@name"},
          %{"auth" => "a\rb"},
          %{"server" => "https://pbx.example.test"},
          %{"port" => 0},
          %{"extension" => "+1222"},
          %{"password" => ""},
          %{"version" => 3},
          %{"id" => "stale"},
          %{"private" => "invalid"}
        ] do
      assert {:error, :invalid_sip_account} =
               SIPAccounts.save(@tenant, Map.merge(attrs, changes), opts)
    end
  end
end
