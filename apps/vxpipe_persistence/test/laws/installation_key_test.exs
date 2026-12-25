defmodule Vxpipe.Persistence.InstallationKeyLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.{CredentialKeyring, InstallationKey}
  @moduletag :laws

  # Snapshot the identity boundary. Authenticated encryption itself is provided by OTP.
  @bound (with {:ok, root} <- InstallationKey.parse(Base.encode16(:crypto.strong_rand_bytes(32))),
               {:ok, ring} <-
                 CredentialKeyring.new("key", %{
                   "other" => :crypto.strong_rand_bytes(32),
                   "key" => :crypto.strong_rand_bytes(32)
                 }),
               {:ok, blob} <- InstallationKey.wrap(root, {"a", 1, "key"}, ring) do
            InstallationKey.unwrap(root, {"a", 1, "key"}, blob) == {:ok, ring} and
              Enum.all?([{"b", 1, "key"}, {"a", 2, "key"}, {"a", 1, "other"}], fn metadata ->
                InstallationKey.unwrap(root, metadata, blob) == {:error, :unreadable_keyring}
              end)
          end)

  laws "wrapped ring" do
    law(reject_substituted_metadata(), expects: @bound == true)
  end
end
