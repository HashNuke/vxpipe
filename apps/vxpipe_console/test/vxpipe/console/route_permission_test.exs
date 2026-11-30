defmodule Vxpipe.Console.RoutePermissionTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Console.RoutePermission

  test "maps tenant reads and writes to separate registered actions" do
    assert RoutePermission.for_request("GET", ["admin", "api", "tenants", "tenant-a", "calls"]) ==
             {:tenant, "calls.read", "tenant-a"}

    assert RoutePermission.for_request("POST", [
             "admin",
             "api",
             "tenants",
             "tenant-a",
             "call-specs"
           ]) ==
             {:tenant, "call_specs.write", "tenant-a"}

    assert RoutePermission.for_request("POST", [
             "admin",
             "api",
             "tenants",
             "tenant-a",
             "credentials"
           ]) ==
             {:tenant, "tenant_api_keys.write", "tenant-a"}
  end

  test "keeps platform writes separate from tenant writes" do
    assert RoutePermission.for_request("POST", ["admin", "api", "platform", "credentials"]) ==
             {:installation, "platform_services.write"}

    assert RoutePermission.for_request("GET", ["admin", "api", "platform", "services"]) ==
             {:installation, "platform_services.read"}
  end

  test "saved credential tests require write permissions in both API scopes" do
    for prefix <- [["api"], ["admin", "api"]] do
      assert RoutePermission.for_request(
               "POST",
               prefix ++ ~w(platform credentials credential-id test)
             ) == {:installation, "platform_services.write"}

      assert RoutePermission.for_request(
               "POST",
               prefix ++ ~w(tenants tenant-a credentials credential-id test)
             ) == {:tenant, "tenant_api_keys.write", "tenant-a"}
    end
  end

  test "tenant credential inventory uses its own read permission" do
    assert RoutePermission.for_request("GET", [
             "admin",
             "api",
             "tenants",
             "tenant-a",
             "credentials"
           ]) ==
             {:tenant, "tenant_services.read", "tenant-a"}
  end

  test "call spec editor lookups require spec read access, not service administration" do
    for resource <- [
          ["providers"],
          ["providers", "openai", "models"]
        ] do
      assert RoutePermission.for_request(
               "GET",
               ["admin", "api", "tenants", "tenant-a" | resource]
             ) == {:tenant, "call_specs.read", "tenant-a"}
    end

    assert RoutePermission.for_request(
             "GET",
             [
               "admin",
               "api",
               "tenants",
               "tenant-a",
               "telephony-services",
               "service-id",
               "numbers"
             ]
           ) == {:tenant, "call_specs.write", "tenant-a"}
  end

  test "does not grant unknown or sample routes by a prefix" do
    assert RoutePermission.for_request("POST", ["admin", "api", "users", "guess"]) == :unknown

    # The configured sample workflow checks the actual actor's call/spec authority.
    assert RoutePermission.for_request("POST", ["admin", "samples", "calls"]) ==
             :authenticated

    assert RoutePermission.for_request("POST", ["admin", "samples", "calls", "guess"]) ==
             :unknown
  end

  test "account mutations reach target-aware policy after authentication" do
    assert RoutePermission.for_request("POST", ["admin", "api", "users"]) == :authenticated

    assert RoutePermission.for_request("PATCH", ["admin", "api", "users", "user-id"]) ==
             :authenticated

    assert RoutePermission.for_request("POST", [
             "admin",
             "api",
             "users",
             "user-id",
             "reset-password"
           ]) == :authenticated

    assert RoutePermission.for_request("GET", ["admin", "api", "users"]) ==
             {:installation, "users.read"}
  end

  test "maps single-connection reads to the same permissions as the full directory" do
    for prefix <- [["admin", "api"], ["api"]] do
      assert RoutePermission.for_request(
               "GET",
               prefix ++ ["tenants", "tenant-a", "service-bindings", "assemblyai", "assemblyai"]
             ) == {:tenant, "tenant_services.read", "tenant-a"}

      assert RoutePermission.for_request(
               "GET",
               prefix ++ ["platform", "services", "assemblyai", "assemblyai"]
             ) == {:installation, "platform_services.read"}
    end
  end
end
