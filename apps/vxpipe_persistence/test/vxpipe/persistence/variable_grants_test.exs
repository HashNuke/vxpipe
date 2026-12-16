defmodule Vxpipe.Persistence.VariableGrantsTest do
  use Vxpipe.Persistence.DataCase, async: true
  alias Vxpipe.Calls.Administration
  alias Vxpipe.Persistence.{CredentialStore, VariableGrants}
  alias Vxpipe.Persistence.Schema.{Flow, Tenant}

  @fields %{"crm" => ["customer.name", "reference"]}
  setup do
    opts = [credential_repository: {CredentialStore, Repo}]
    {:ok, tenant, key} = Administration.bootstrap_tenant("Support", [:calls], opts)
    {:ok, another, other_key} = Administration.bootstrap_tenant("Second", [:calls], opts)
    {:ok, admin} = Administration.issue_api_key(tenant.key, "admin", [:admin], opts)

    %{
      tenant: tenant.key,
      key: key.id,
      admin: admin.id,
      other: other_key.id,
      flow: flow(tenant.key),
      other_flow: flow(another.key),
      opts: opts
    }
  end

  test "administrators can review only the active calls key’s own field grants", ctx do
    assert {:ok, []} = VariableGrants.list(Repo, ctx.tenant, ctx.key)
    assert :ok = VariableGrants.replace(Repo, ctx.tenant, ctx.key, ctx.flow, @fields)

    assert VariableGrants.list(Repo, ctx.tenant, ctx.key) ==
             {:ok, [%{flow_id: ctx.flow, fields: @fields}]}

    for key <- [ctx.admin, ctx.other, "bad"] do
      assert {:error, :forbidden} = VariableGrants.list(Repo, ctx.tenant, key)
    end

    assert {:ok, _} = Administration.revoke_api_key(ctx.tenant, ctx.key, ctx.opts)
    assert {:error, :forbidden} = VariableGrants.list(Repo, ctx.tenant, ctx.key)
  end

  defp flow(tenant) do
    stored = Repo.get_by!(Tenant, key: tenant)
    Repo.insert!(%Flow{tenant_id: stored.id}).id |> Integer.to_string()
  end

  test "requires a tenant calls key with an explicit flow-local field grant", ctx do
    %{key: key, tenant: tenant, flow: flow} = ctx

    for invalid <- [nil, "invalid", "invalid" <> <<0>>, <<255>>] do
      assert {:error, :forbidden} = VariableGrants.fetch(Repo, invalid, key, flow)
      assert {:error, :forbidden} = VariableGrants.replace(Repo, invalid, key, flow, @fields)
    end

    assert {:error, :forbidden} = VariableGrants.fetch(Repo, tenant, key, flow)

    for {id, flow_id} <- [
          {ctx.admin, flow},
          {ctx.other, flow},
          {key, ctx.other_flow},
          {key, "bad"}
        ] do
      assert {:error, :forbidden} = VariableGrants.replace(Repo, tenant, id, flow_id, @fields)
    end

    for bad <- [nil, %{"crm" => []}, %{"crm" => ["x\0y"]}] do
      assert {:error, :invalid_grant} = VariableGrants.replace(Repo, tenant, key, flow, bad)
    end

    assert :ok = VariableGrants.replace(Repo, tenant, key, flow, @fields)
    assert {:ok, @fields} = VariableGrants.fetch(Repo, tenant, key, flow)
    assert {:error, :forbidden} = VariableGrants.fetch(Repo, tenant, key, flow(tenant))
    assert {:error, :forbidden} = VariableGrants.fetch(Repo, tenant, ctx.other, flow)

    assert :ok = VariableGrants.replace(Repo, tenant, key, flow, %{"crm" => ["reference"]})
    assert {:ok, %{"crm" => ["reference"]}} = VariableGrants.fetch(Repo, tenant, key, flow)
    assert :ok = VariableGrants.replace(Repo, tenant, key, flow, %{})
    assert {:error, :forbidden} = VariableGrants.fetch(Repo, tenant, key, flow)
    assert :ok = VariableGrants.replace(Repo, tenant, key, flow, @fields)
    assert {:ok, _} = Administration.revoke_api_key(tenant, key, ctx.opts)
    assert {:error, :forbidden} = VariableGrants.fetch(Repo, tenant, key, flow)
  end
end
