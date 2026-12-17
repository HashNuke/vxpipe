defmodule Vxpipe.Persistence.DataDestinationStoreTest do
  use Vxpipe.Persistence.DataCase, async: true
  alias Vxpipe.Persistence.{CredentialKeyring, DataDestinationStore}
  alias Vxpipe.Persistence.Schema.Tenant

  @url "https://example.com/crm"
  setup do
    {:ok, keyring} =
      CredentialKeyring.new("current", %{"current" => :crypto.strong_rand_bytes(32)})

    for key <- ["example-tenant-a", "example-tenant-b"],
        do: Repo.insert!(%Tenant{key: key, name: "Example"})

    %{ctx: [repo: Repo, keyring: keyring], tenant: "example-tenant-a"}
  end

  test "tenant-scoped webhook pins URL and revision, separates callback and signing keys",
       %{ctx: ctx, tenant: tenant} do
    assert {:ok, issued} = DataDestinationStore.create(ctx, tenant, @url)
    assert {:ok, pin} = DataDestinationStore.resolve(ctx, tenant, @url)
    assert pin.revision == 1
    refute Map.has_key?(pin, :fields)
    assert issued.id == pin.id
    assert {:error, :not_found} = DataDestinationStore.resolve(ctx, "example-tenant-b", @url)
    assert {:ok, ^pin} = DataDestinationStore.authenticate(ctx, issued.callback_token)

    for token <- [issued.signing_key, "bad", nil],
        do: assert({:error, :unauthorized} = DataDestinationStore.authenticate(ctx, token))

    assert {:ok, [key]} = DataDestinationStore.signing_keys(ctx, pin)
    assert key == issued.signing_key
    refute inspect(issued) =~ key
    refute inspect(issued) =~ issued.callback_token

    assert {:error, :not_found} =
             DataDestinationStore.signing_keys(
               ctx,
               Map.put(pin, :fields, %{"other" => ["field"]})
             )

    assert {:error, :not_found} =
             DataDestinationStore.signing_keys(ctx, %{pin | url: "https://example.com/other"})
  end

  test "overlapping signing keys, callback rotation and disable invalidate old access", %{
    ctx: ctx,
    tenant: tenant
  } do
    {:ok, first} = DataDestinationStore.create(ctx, tenant, @url)
    {:ok, pin} = DataDestinationStore.resolve(ctx, tenant, @url)
    assert {:ok, second} = DataDestinationStore.rotate(ctx, tenant, pin.id)

    assert {:error, :unauthorized} =
             DataDestinationStore.authenticate(ctx, first.callback_token)

    assert {:ok, ^pin} = DataDestinationStore.authenticate(ctx, second.callback_token)
    assert {:ok, keys} = DataDestinationStore.signing_keys(ctx, pin)
    assert keys == [second.signing_key, first.signing_key]
    assert :ok = DataDestinationStore.retire_previous(ctx, tenant, pin.id)
    assert {:ok, [key]} = DataDestinationStore.signing_keys(ctx, pin)
    assert key == second.signing_key
    assert {:error, :not_found} = DataDestinationStore.disable(ctx, "example-tenant-b", pin.id)
    assert :ok = DataDestinationStore.disable(ctx, tenant, pin.id)
    assert :ok = DataDestinationStore.disable(ctx, tenant, pin.id)
    assert {:error, :not_found} = DataDestinationStore.signing_keys(ctx, pin)

    assert {:error, :unauthorized} =
             DataDestinationStore.authenticate(ctx, second.callback_token)

    assert {:error, :not_found} = DataDestinationStore.resolve(ctx, tenant, @url)
  end

  test "callback tokens resolve exactly one active destination without a tenant parameter", %{
    ctx: ctx,
    tenant: tenant
  } do
    other = "example-tenant-b"
    {:ok, first} = DataDestinationStore.create(ctx, tenant, @url)
    {:ok, second} = DataDestinationStore.create(ctx, other, @url)
    {:ok, pin} = DataDestinationStore.resolve(ctx, tenant, @url)
    {:ok, different} = DataDestinationStore.resolve(ctx, other, @url)
    assert {:ok, ^pin} = DataDestinationStore.authenticate(ctx, first.callback_token)
    assert {:ok, ^different} = DataDestinationStore.authenticate(ctx, second.callback_token)
    assert {:ok, rotated} = DataDestinationStore.rotate(ctx, tenant, pin.id)
    assert {:ok, ^pin} = DataDestinationStore.authenticate(ctx, rotated.callback_token)
    assert :ok = DataDestinationStore.disable(ctx, tenant, pin.id)
    assert :ok = DataDestinationStore.disable(ctx, tenant, pin.id)

    for invalid <- [first.callback_token, rotated.callback_token, rotated.signing_key, nil, "bad"] do
      assert {:error, :unauthorized} = DataDestinationStore.authenticate(ctx, invalid)
    end

    assert {:ok, ^different} = DataDestinationStore.authenticate(ctx, second.callback_token)
  end

  test "malformed pins and unsafe webhook URLs fail closed", %{ctx: ctx, tenant: tenant} do
    for pin <- [
          %{},
          %{id: nil, tenant: tenant},
          %{id: "bad", tenant: tenant},
          %{id: Ecto.UUID.generate(), tenant: <<255>>},
          %{id: Ecto.UUID.generate(), tenant: nil}
        ] do
      assert {:error, :not_found} = DataDestinationStore.signing_keys(ctx, pin)
    end

    for url <- [
          <<255>>,
          "http://example.org",
          "https://user@example.com",
          "https://example.org/#pwd",
          "https://example.com/x y",
          123
        ] do
      assert {:error, :invalid_destination} =
               DataDestinationStore.create(ctx, tenant, url)
    end
  end
end
