defmodule Vxpipe.Calls.DataDestinationsTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Calls.{DataDestinations, Principal}
  @tenant "AAAAAAAAAAAAAAAA"
  @id "abcdef01-1111-4111-8111-111111111111"
  @url "https://example.com/crm"
  @fields %{"crm" => ["found"]}
  @pin %{id: @id, url: @url, tenant: @tenant, revision: 1}
  @admin %Principal{tenant_key: @tenant, api_key_id: "key", scopes: MapSet.new([:admin])}
  defp options(pin \\ @pin),
    do: [
      data_destination_repository: {__MODULE__, pin},
      variable_grant_repository: {__MODULE__, pin}
    ]

  def register(_, @pin, request) do
    send(self(), {:registered, request})
    {:ok, %{caller_id_name: "Example"}}
  end

  test "registration persists the exact routing scope before delivery without any caller context" do
    route = %{
      id: @id,
      tenant_id: @tenant,
      call_id: "call",
      incarnation_id: "room1",
      room_id: "room",
      participant_key: "intake",
      participant_id: "part1",
      activation_id: "act1",
      requested_at: ~U[2026-01-01 10:00:00Z],
      expires_at: ~U[2026-01-01 10:02:00Z]
    }

    attempt =
      Map.merge(route, %{
        binding: %{destination: @pin},
        connection: make_ref(),
        variables: %{"private" => "value"}
      })

    assert {:ok, %{caller_id_name: "Example"}} =
             DataDestinations.register([data_request_repository: {__MODULE__, nil}], attempt)

    assert_received {:registered, ^route}
  end

  def resolve(pin, @tenant, @url), do: {:ok, pin}
  def list(pin, @tenant), do: [Map.put(pin, :ciphertext, "private")]
  def list(_, @tenant, "key"), do: {:ok, [%{flow_id: "1", fields: @fields}]}
  def create(_, @tenant, @url), do: {:ok, :issued}
  def rotate(_, @tenant, @id), do: {:ok, :rotated}
  def disable(_, @tenant, @id), do: :ok
  def verification(_, @tenant), do: {:ok, :public}
  def rotate_signing(_, @tenant, 1), do: {:ok, :overlap}
  def retire_signing(_, @tenant, 2), do: {:ok, :retired}
  def replace(_, @tenant, "key", "1", @fields), do: :ok

  test "only tenant administrators may provision, rotate, revoke and assign machine grants" do
    for actor <- [
          nil,
          %{@admin | scopes: MapSet.new([:calls])},
          %{@admin | tenant_key: "BBBBBBBBBBBBBBBB"}
        ] do
      for action <- [
            :list,
            {:create, @url},
            {:rotate, @id},
            :verification,
            {:rotate_signing, 1},
            {:retire_signing, 2},
            {:disable, @id},
            {:grants, "key"},
            {:grant, "key", "1", @fields}
          ] do
        assert {:error, :forbidden} = DataDestinations.manage(actor, @tenant, action, options())
      end
    end

    assert {:ok, [%{flow_id: "1", fields: @fields}]} =
             DataDestinations.manage(@admin, @tenant, {:grants, "key"}, options())

    assert {:ok, [@pin]} = DataDestinations.manage(@admin, @tenant, :list, options())

    assert {:ok, :issued} =
             DataDestinations.manage(@admin, @tenant, {:create, @url}, options())

    assert {:ok, :rotated} = DataDestinations.manage(@admin, @tenant, {:rotate, @id}, options())
    assert {:ok, :public} = DataDestinations.manage(@admin, @tenant, :verification, options())

    assert {:ok, :overlap} =
             DataDestinations.manage(@admin, @tenant, {:rotate_signing, 1}, options())

    assert {:ok, :retired} =
             DataDestinations.manage(@admin, @tenant, {:retire_signing, 2}, options())

    assert {:error, :invalid_destination} =
             DataDestinations.manage(@admin, @tenant, {:rotate_signing, 0}, options())

    assert {:error, :invalid_destination} =
             DataDestinations.manage(@admin, @tenant, {:retire_previous, @id}, options())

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
