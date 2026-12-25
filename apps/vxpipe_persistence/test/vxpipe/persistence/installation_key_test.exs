defmodule Vxpipe.Persistence.InstallationKeyTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Persistence.{CredentialKeyring, InstallationKey}

  test "only an explicit 32-byte hexadecimal root is accepted and inspect hides it" do
    secret = Base.encode16(:crypto.strong_rand_bytes(32))
    assert {:ok, root} = InstallationKey.parse(secret)
    assert {:ok, ^root} = InstallationKey.parse(String.downcase(secret))
    refute inspect(root) =~ secret
    refute inspect(root) =~ inspect(Base.decode16!(secret))

    for value <- [
          nil,
          "",
          secret <> " ",
          String.duplicate("x", 64),
          String.duplicate("0", 64),
          String.slice(secret, 1..-1//1)
        ] do
      assert {:error, :invalid_installation_key} = InstallationKey.parse(value)
    end
  end

  test "the wrapped ring authenticates every key, active ID, installation, version and revision" do
    {:ok, root} = InstallationKey.parse(Base.encode16(:crypto.strong_rand_bytes(32)))
    {:ok, other} = InstallationKey.parse(Base.encode16(:crypto.strong_rand_bytes(32)))
    keys = %{"one" => :crypto.strong_rand_bytes(32), "two" => :crypto.strong_rand_bytes(32)}
    {:ok, ring} = CredentialKeyring.new("two", keys)
    context = {Ecto.UUID.generate(), 1, "two"}
    {:ok, blob} = InstallationKey.wrap(root, context, ring)
    assert {:ok, ^ring} = InstallationKey.unwrap(root, context, blob)
    assert {:ok, second} = InstallationKey.wrap(root, context, ring)
    refute second == blob
    for key <- Map.values(keys), do: refute(String.contains?(blob, key))
    <<_version, rest::binary>> = blob

    for {key, metadata, data} <- [
          {other, context, blob},
          {root, put_elem(context, 0, Ecto.UUID.generate()), blob},
          {root, put_elem(context, 1, 2), blob},
          {root, put_elem(context, 2, "one"), blob},
          {root, context, <<2, rest::binary>>},
          {root, context, blob <> "!"},
          {root, context, <<>>}
        ] do
      assert {:error, :unreadable_keyring} = InstallationKey.unwrap(key, metadata, data)
    end

    assert {:error, :invalid_credential_keyring} =
             InstallationKey.wrap(root, put_elem(context, 2, "one"), ring)
  end

  test "legacy settings reject duplicate IDs even with different JSON escapes" do
    value = Base.encode64(:crypto.strong_rand_bytes(32))
    encoded = ~s({"a":"#{value}","\\u0061":"#{value}"})
    assert {:error, :invalid_credential_keyring} = CredentialKeyring.from_config("a", encoded)
  end

  test "a full import has a single rotation slot and invalid rings cannot be persisted" do
    keys = Map.new(1..32, fn n -> {Integer.to_string(n), :crypto.strong_rand_bytes(32)} end)
    {:ok, root} = InstallationKey.parse(Base.encode16(:crypto.strong_rand_bytes(32)))
    {:ok, ring} = CredentialKeyring.new("1", keys)
    context = {"installation", 2, "1"}

    for invalid <- [
          Map.delete(keys, "1"),
          Map.put(keys, "1", "short"),
          Map.put(keys, "2", root.bytes),
          Map.merge(keys, %{
            "33" => :crypto.strong_rand_bytes(32),
            "34" => :crypto.strong_rand_bytes(32)
          })
        ] do
      assert {:error, :invalid_credential_keyring} =
               InstallationKey.wrap(root, context, %{ring | keys: invalid})
    end

    {:ok, expanded} =
      CredentialKeyring.managed("33", Map.put(keys, "33", :crypto.strong_rand_bytes(32)))

    next = {"installation", 3, "33"}
    assert {:ok, blob} = InstallationKey.wrap(root, next, expanded)
    assert {:ok, ^expanded} = InstallationKey.unwrap(root, next, blob)
  end
end
