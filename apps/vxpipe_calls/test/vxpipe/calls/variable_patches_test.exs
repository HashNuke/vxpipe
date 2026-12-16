defmodule Vxpipe.Calls.VariablePatchesTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Calls
  alias Vxpipe.Calls.PreparedCall

  @tenant "AAAAAAAAAAAAAAAA"
  @call "11111111-1111-4111-8111-111111111111"
  @id "22222222-2222-4222-8222-222222222222"
  @fields %{"crm" => ["name"]}
  @destination %{
    id: "destination",
    tenant: @tenant,
    revision: 1,
    fields: @fields,
    url: "https://example.com/crm"
  }
  @values %{"crm" => %{"name" => "Demo"}}
  @response %{"request_id" => @id, "variables" => @values}
  @api %{"variables" => @values}
  @token "vxd_" <> String.duplicate("x", 43)
  @digest :crypto.hash(:sha256, "example")
  @receipt %{
    global_revision: 1,
    section_revisions: %{"crm" => 1},
    notification: :pending,
    event_id: "event"
  }

  def authenticate(pin, @tenant, @token), do: {:ok, pin}
  def authenticate(_, _, _), do: {:error, :unauthorized}
  def fetch_api_key_by_digest(record, @digest), do: {:ok, record}
  def fetch_api_key_by_digest(_, _), do: {:error, :not_found}
  def fetch_call(call, @tenant, @call), do: {:ok, call}
  def fetch_call(_, _, _), do: {:error, :not_found}
  def fetch(scope, @tenant, "key", "flow"), do: scope

  def patch_variables(principal, id, values) do
    send(self(), {:applied, principal, id, values})
    {:ok, @receipt}
  end

  defp opts(overrides) do
    call =
      struct(PreparedCall,
        tenant_key: @tenant,
        id: @call,
        room_id: "room",
        incarnation_id: "incarnation",
        state: :running,
        flow_id: "flow",
        incarnation_binding_verified: true,
        plan: %{data_requests: %{"intake" => %{destination: @destination}}}
      )

    key = %{tenant_key: @tenant, scopes: MapSet.new([:calls]), id: "key", revoked_at: nil}

    [
      data_destination_repository: {__MODULE__, Keyword.get(overrides, :pin, @destination)},
      credential_repository: {__MODULE__, Map.merge(key, Keyword.get(overrides, :key, %{}))},
      call_repository: {__MODULE__, Map.merge(call, Keyword.get(overrides, :call, %{}))},
      variable_grant_repository: {__MODULE__, Keyword.get(overrides, :grant, {:ok, @fields})},
      variable_writer: __MODULE__
    ]
  end

  defp patch(token, body, key, overrides \\ []) do
    Calls.patch_variables(token, @tenant, @call, body, key, true, opts(overrides))
  end

  test "a callback uses the exact destination and server-selected incarnation" do
    assert {:ok, @receipt} = patch(@token, @response, nil)

    assert_received {:applied,
                     %{
                       source: :data_request,
                       destination: @destination,
                       tenant_id: @tenant,
                       call_id: @call,
                       room_id: "room",
                       incarnation_id: "incarnation",
                       live: true
                     }, @id, @values}

    assert {:error, :unauthorized} = patch("vxd_bad", @response, nil)

    assert {:error, :not_found} =
             patch(@token, @response, nil, pin: %{@destination | id: "other"})

    assert {:error, :not_found} =
             patch(@token, @response, nil, call: %{tenant_key: "BBBBBBBBBBBBBBBB"})

    for body <- [
          @api,
          %{},
          Map.put(@response, "request_id", "bad"),
          Map.put(@response, "source", "api"),
          Map.put(@response, "live", true)
        ] do
      assert {:error, :invalid_patch} = patch(@token, body, nil)
    end

    refute_received {:applied, _, _, _}
  end

  test "ordinary API writes require explicit tenant, calls scope, grant and key" do
    assert {:error, :forbidden} = patch("example", @api, "retry", grant: {:ok, %{}})
    assert {:ok, @receipt} = patch("example", @api, "retry")

    assert_received {:applied, %{source: :api, principal_id: "key", outputs: @fields}, "retry",
                     @values}

    assert {:error, :forbidden} = patch("example", @api, "retry", grant: {:error, :forbidden})

    assert {:error, :forbidden} =
             patch("example", @api, "retry", key: %{scopes: MapSet.new([:admin])})

    assert {:error, :forbidden} =
             patch("example", @api, "retry", key: %{tenant_key: "BBBBBBBBBBBBBBBB"})

    assert {:error, :unauthorized} = patch("bad", @api, "retry")

    assert {:error, :unauthorized} =
             patch("example", @api, "retry", key: %{revoked_at: DateTime.utc_now()})

    assert {:error, :invalid_patch} = patch("example", @response, "retry")

    for id <- [nil, "", "bad\n", String.duplicate("a", 257)] do
      assert {:error, :invalid_patch} = patch("example", @api, id)
    end

    refute_received {:applied, _, _, _}
  end

  test "a lost, hanging up, ended or unbound call has no archive fallback" do
    for changes <- [
          %{state: :ended},
          %{state: :failed},
          %{hangup_requested_at: DateTime.utc_now()}
        ] do
      assert {:error, :expired} = patch(@token, @response, nil, call: changes)
    end

    for changes <- [
          %{state: :admitting},
          %{incarnation_id: nil},
          %{incarnation_binding_verified: false}
        ] do
      assert {:error, :unavailable} = patch(@token, @response, nil, call: changes)
    end

    refute_received {:applied, _, _, _}
  end
end
