defmodule Vxpipe.Calls.DataDestinationsTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Calls.{DataDestinations, Principal}
  @tenant "AAAAAAAAAAAAAAAA"
  @id "abcdef01-1111-4111-8111-111111111111"
  @url "https://example.com/crm"
  @fields %{"crm" => ["found"]}
  @pin %{id: @id, url: @url, tenant: @tenant, fields: @fields, revision: 1}
  @admin %Principal{tenant_key: @tenant, api_key_id: "key", scopes: MapSet.new([:admin])}
  defp options(pin \\ @pin),
    do: [
      data_destination_repository: {__MODULE__, pin},
      variable_grant_repository: {__MODULE__, pin}
    ]

  def resolve(pin, @tenant, @url), do: {:ok, pin}
  def list(pin, @tenant), do: [Map.put(pin, :ciphertext, "private")]
  def create(_, @tenant, @url, @fields), do: {:ok, :issued}
  def rotate(_, @tenant, @id), do: {:ok, :rotated}
  def disable(_, @tenant, @id), do: :ok
  def retire_previous(_, @tenant, @id), do: :ok
  def replace(_, @tenant, "key", "1", @fields), do: :ok

  test "only tenant administrators may provision, rotate, revoke and assign machine grants" do
    for actor <- [
          nil,
          %{@admin | scopes: MapSet.new([:calls])},
          %{@admin | tenant_key: "BBBBBBBBBBBBBBBB"}
        ] do
      for action <- [
            :list,
            {:create, @url, @fields},
            {:rotate, @id},
            {:retire_previous, @id},
            {:disable, @id},
            {:grant, "key", "1", @fields}
          ] do
        assert {:error, :forbidden} = DataDestinations.manage(actor, @tenant, action, options())
      end
    end

    assert {:ok, [@pin]} = DataDestinations.manage(@admin, @tenant, :list, options())

    assert {:ok, :issued} =
             DataDestinations.manage(@admin, @tenant, {:create, @url, @fields}, options())

    assert {:ok, :rotated} = DataDestinations.manage(@admin, @tenant, {:rotate, @id}, options())
    assert :ok = DataDestinations.manage(@admin, @tenant, {:retire_previous, @id}, options())
    assert :ok = DataDestinations.manage(@admin, @tenant, {:disable, @id}, options())

    assert :ok =
             DataDestinations.manage(@admin, @tenant, {:disable, String.upcase(@id)}, options())

    assert {:error, :invalid_destination} =
             DataDestinations.manage(@admin, @tenant, {:disable, "bad"}, options())

    assert :ok =
             DataDestinations.manage(@admin, @tenant, {:grant, "key", "1", @fields}, options())
  end

  test "a replacement at the same URL cannot restore an old pin" do
    assert :ok = DataDestinations.check(options(), @pin)
    assert {:error, :revoked} = DataDestinations.check(options(%{@pin | id: "replacement"}), @pin)
    assert {:error, :revoked} = DataDestinations.check(options(%{@pin | revision: 2}), @pin)
  end
end
