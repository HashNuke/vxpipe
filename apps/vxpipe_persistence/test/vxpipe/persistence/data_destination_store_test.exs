defmodule Vxpipe.Persistence.DataDestinationStoreTest do
  use Vxpipe.Persistence.DataCase, async: true
  alias Vxpipe.Persistence.{DataDestinationStore, TenantWebhookKeys}
  alias Vxpipe.Persistence.Schema.{DataDestination, Tenant, TenantWebhookKey}

  @url "https://example.com/crm"
  @message "3d37565b-a8c0-4b6c-9b5b-59571fe71e9c"
  @time 1_780_924_201
  @body ~s({"event": "test"})

  setup do
    ctx = TenantWebhookKeys.configured(Repo)

    for key <- ["example-tenant-a", "example-tenant-b"] do
      tenant = Repo.insert!(%Tenant{key: key, name: "Example"})
      :ok = TenantWebhookKeys.provision(ctx, tenant)
    end

    %{ctx: ctx, tenant: "example-tenant-a"}
  end

  defp sign(ctx, pin), do: DataDestinationStore.sign_delivery(ctx, pin, @message, @body, @time)

  defp signatures(ctx, pin) do
    assert {:ok, headers} = sign(ctx, pin)
    String.split(Map.fetch!(Map.new(headers), "webhook-signature"))
  end

  defp verifies?("whpk_" <> key, pin, "v2a," <> signature) do
    data = :crypto.hash(:sha256, Enum.join([pin.id, @message, @time, @body], "."))

    :crypto.verify(:eddsa, :none, data, Base.decode64!(signature), [Base.decode64!(key), :ed25519])
  end

  test "two URLs use one tenant key and require the intended endpoint ID", %{
    ctx: ctx,
    tenant: tenant
  } do
    {:ok, issued} = DataDestinationStore.create(ctx, tenant, @url)
    {:ok, other} = DataDestinationStore.create(ctx, tenant, @url <> "/billing")
    {:ok, foreign} = DataDestinationStore.create(ctx, "example-tenant-b", @url)
    assert [public] = issued.public_keys
    assert other.public_keys == [public]
    assert [different] = foreign.public_keys
    refute public == different
    refute Map.has_key?(issued, :signing_key)
    refute inspect(issued) =~ issued.callback_token
    assert is_nil(Repo.get!(DataDestination, issued.id).ciphertext)
    assert {:ok, pin} = DataDestinationStore.resolve(ctx, tenant, @url)
    assert pin.revision == 1
    assert issued.id == pin.id
    refute Map.has_key?(pin, :fields)
    {:ok, second} = DataDestinationStore.authenticate(ctx, other.callback_token)
    assert {:ok, ^pin} = DataDestinationStore.authenticate(ctx, issued.callback_token)
    assert {:error, :unauthorized} = DataDestinationStore.authenticate(ctx, public)
    [signature] = signatures(ctx, pin)
    assert verifies?(public, pin, signature)
    assert verifies?(public, second, hd(signatures(ctx, second)))
    refute verifies?(different, pin, signature)
    refute verifies?(public, second, signature)

    for wrong <- [
          %{pin | url: @url <> "/other"},
          %{pin | tenant: "example-tenant-b"},
          Map.put(pin, :fields, %{})
        ] do
      assert {:error, :not_found} = sign(ctx, wrong)
    end
  end

  test "tenant signing rotation overlaps everywhere and never rotates callback tokens", %{
    ctx: ctx,
    tenant: tenant
  } do
    {:ok, first} = DataDestinationStore.create(ctx, tenant, @url)
    {:ok, second} = DataDestinationStore.create(ctx, tenant, @url <> "/second")
    [previous] = first.public_keys

    assert {:ok, %{version: 2, public_keys: [fresh, ^previous]}} =
             DataDestinationStore.rotate_signing(ctx, tenant, 1)

    assert {:error, :destination_conflict} = DataDestinationStore.rotate_signing(ctx, tenant, 1)
    assert {:error, :destination_conflict} = DataDestinationStore.rotate_signing(ctx, tenant, 2)
    assert {:error, :destination_conflict} = DataDestinationStore.retire_signing(ctx, tenant, 1)
    assert {:ok, %{version: 1}} = DataDestinationStore.verification(ctx, "example-tenant-b")

    for dest <- [first, second] do
      assert {:ok, pin} = DataDestinationStore.authenticate(ctx, dest.callback_token)
      assert [new, old] = signatures(ctx, pin)
      assert verifies?(fresh, pin, new)
      assert verifies?(previous, pin, old)
    end

    assert {:ok, %{version: 3, public_keys: [^fresh]}} =
             DataDestinationStore.retire_signing(ctx, tenant, 2)

    assert {:ok, pin} = DataDestinationStore.authenticate(ctx, first.callback_token)
    assert [new] = signatures(ctx, pin)
    assert verifies?(fresh, pin, new)
    refute verifies?(previous, pin, new)

    assert {:ok, rotated} = DataDestinationStore.rotate(ctx, tenant, pin.id)
    assert rotated.public_keys == [fresh]
    assert rotated.version == 3
    assert {:error, :unauthorized} = DataDestinationStore.authenticate(ctx, first.callback_token)
    assert {:ok, ^pin} = DataDestinationStore.authenticate(ctx, rotated.callback_token)
    assert {:error, :not_found} = DataDestinationStore.disable(ctx, "example-tenant-b", pin.id)
    assert :ok = DataDestinationStore.disable(ctx, tenant, pin.id)
    assert {:error, :not_found} = sign(ctx, pin)
    assert {:error, :not_found} = DataDestinationStore.resolve(ctx, tenant, @url)
    assert {:ok, remaining} = DataDestinationStore.authenticate(ctx, second.callback_token)
    assert [last] = signatures(ctx, remaining)
    assert verifies?(fresh, remaining, last)
  end

  test "a missing encryption key or ciphertext copied from another tenant cannot sign", %{
    ctx: ctx,
    tenant: tenant
  } do
    {:ok, _} = DataDestinationStore.create(ctx, tenant, @url)
    {:ok, pin} = DataDestinationStore.resolve(ctx, tenant, @url)
    assert {:error, :credential_key_unavailable} = sign(Keyword.delete(ctx, :keyring), pin)
    owner = Repo.get_by!(Tenant, key: tenant)
    other = Repo.get_by!(Tenant, key: "example-tenant-b")
    foreign = Repo.get!(TenantWebhookKey, other.id)

    Repo.get!(TenantWebhookKey, owner.id)
    |> Ecto.Changeset.change(ciphertext: foreign.ciphertext, public_keys: foreign.public_keys)
    |> Repo.update!()

    assert {:error, :provider_credential_unreadable} = sign(ctx, pin)

    assert {:error, :provider_credential_unreadable} =
             DataDestinationStore.rotate_signing(ctx, tenant, 1)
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

    for invalid <- [
          first.callback_token,
          rotated.callback_token,
          hd(rotated.public_keys),
          nil,
          "bad"
        ] do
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
      assert {:error, :not_found} = sign(ctx, pin)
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
