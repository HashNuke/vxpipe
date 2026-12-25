defmodule Vxpipe.Calls.StaffCallerIdTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{
    Administration,
    FlowAuthoring,
    Flows,
    PreparedCallFactory,
    Principal,
    TestMemoryRepository,
    TestTelephonyServiceRepository
  }

  @first "+15550001201"
  @second "+15550001202"

  setup do
    repo = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repo),
      flow_repository: TestMemoryRepository.flow_repository(repo),
      registries: %{host_tools: %{}}
    ]

    assert {:ok, tenant, _} =
             Administration.bootstrap_tenant("Staff caller ID", [:admin], options)

    services = TestTelephonyServiceRepository.repository([tenant])
    inventory = start_supervised!({Agent, fn -> MapSet.new() end})
    observer = self()

    reader = fn snapshot, %{search: number, page: page} ->
      send(observer, {:inventory, snapshot.service.id, number, page})

      case {Agent.get(inventory, & &1), page} do
        {:unavailable, _} ->
          {:error, :phone_numbers_unavailable}

        {_, nil} ->
          {:ok, %{numbers: [%{number: number <> "0"}], next_page: "second"}}

        {available, "second"} ->
          numbers = if MapSet.member?(available, number), do: [%{number: number}], else: []
          {:ok, %{numbers: numbers, next_page: nil}}
      end
    end

    actor = %Principal{tenant_key: tenant.key, api_key_id: "author", scopes: MapSet.new([:admin])}

    [
      actor: actor,
      tenant: tenant.key,
      inventory: inventory,
      options:
        Keyword.merge(options, telephony_service_repository: services, number_reader: reader)
    ]
  end

  test "a missing caller ID saves as a correctable connection issue", ctx do
    input =
      source()
      |> update_in(["participants", "one", "connection"], &Map.delete(&1, "caller_id"))
      |> update_in(["participants"], &Map.delete(&1, "two"))

    assert {:ok, draft} = FlowAuthoring.save(ctx.actor, ctx.tenant, input, ctx.options)

    assert [{"caller_id_required", ["participants", "one", "connection", "caller_id"]}] =
             issues(draft.validation_errors)

    refute_received {:inventory, _, _, _}
  end

  test "publish refreshes two inventory issues on the same revision and retains an unrelated issue",
       ctx do
    input =
      source() |> update_in(["defaults", "capabilities"], &Map.delete(&1, "model_inference"))

    assert {:ok, draft} = FlowAuthoring.save(ctx.actor, ctx.tenant, input, ctx.options)
    assert {:ok, stored} = Flows.fetch(ctx.tenant, draft.flow_id, draft.revision, ctx.options)
    first_findings = issues(stored.validation_errors)
    assert length(first_findings) == 3

    for name <- ["one", "two"] do
      assert {"caller_id_not_in_inventory", ["participants", name, "connection", "caller_id"]} in first_findings
    end

    Agent.update(ctx.inventory, fn _ -> MapSet.new([@first, @second]) end)
    assert {:error, {:flow_not_publishable, remaining}} = publish(ctx, draft)
    assert [{"missing_model_selection", _}] = issues(remaining)
    assert {:ok, fetched} = Flows.fetch(ctx.tenant, draft.flow_id, draft.revision, ctx.options)
    assert fetched.validation_errors == remaining
  end

  test "inventory is refreshed on unchanged publication and on call preparation", ctx do
    assert {:ok, draft} = FlowAuthoring.save(ctx.actor, ctx.tenant, source(), ctx.options)
    assert {:error, {:flow_not_publishable, absent}} = publish(ctx, draft)
    assert length(absent) == 2
    Agent.update(ctx.inventory, fn _ -> MapSet.new([@first, @second]) end)
    assert {:ok, published} = publish(ctx, draft)
    assert published.validation_errors == []
    Agent.update(ctx.inventory, fn _ -> MapSet.new([@second]) end)
    assert {:error, {:flow_not_publishable, [removed]}} = publish(ctx, draft)

    assert [{"caller_id_not_in_inventory", ["participants", "one", "connection", "caller_id"]}] ==
             issues([removed])

    assert {:error, %{code: :caller_id_not_in_inventory}} =
             PreparedCallFactory.build(published, %{}, :web, ctx.options)

    Agent.update(ctx.inventory, fn _ -> :unavailable end)
    assert {:error, %{code: :phone_numbers_unavailable, retryable: true}} = publish(ctx, draft)

    assert {:error, %{code: :phone_numbers_unavailable, retryable: true}} =
             FlowAuthoring.save(ctx.actor, ctx.tenant, source(), ctx.options)
  end

  test "editable caller-ID issues survive fetch and publish until a corrected revision", ctx do
    Agent.update(ctx.inventory, fn _ -> MapSet.new([@first, @second]) end)

    for {choice, expected} <- [
          {nil, "caller_id_required"},
          {%{"type" => "number", "number" => "123"}, "caller_id_invalid"},
          {%{"type" => "incoming_number"}, "caller_id_incoming_unavailable"},
          {%{"type" => "number", "number" => "+15559990000"}, "caller_id_not_in_inventory"}
        ] do
      input =
        update_in(source(), ["participants", "one", "connection"], fn connection ->
          if choice,
            do: Map.put(connection, "caller_id", choice),
            else: Map.delete(connection, "caller_id")
        end)

      assert {:ok, draft} = FlowAuthoring.save(ctx.actor, ctx.tenant, input, ctx.options)
      assert {:ok, fetched} = Flows.fetch(ctx.tenant, draft.flow_id, draft.revision, ctx.options)

      assert [{^expected, ["participants", "one", "connection", "caller_id"]}] =
               issues(fetched.validation_errors)

      assert {:error, {:flow_not_publishable, errors}} = publish(ctx, draft)
      assert errors == fetched.validation_errors
      opts = Keyword.merge(ctx.options, flow_id: draft.flow_id, base_revision: draft.revision)
      assert {:ok, corrected} = FlowAuthoring.save(ctx.actor, ctx.tenant, source(), opts)
      assert {:ok, %{validation_errors: []}} = publish(ctx, corrected)
    end
  end

  test "different services sharing one carrier application cannot borrow the incoming number",
       ctx do
    {repo, bindings} = ctx.options[:telephony_service_repository]
    snapshot = Map.fetch!(bindings, {ctx.tenant, "primary-phone"})

    other = %{
      snapshot
      | service: %{snapshot.service | name: "other-service", id: Vxpipe.Calls.PublicId.uuid()}
    }

    opts =
      Keyword.put(
        ctx.options,
        :telephony_service_repository,
        {repo, Map.put(bindings, {ctx.tenant, "other-service"}, other)}
      )

    input =
      phone_source(@first)
      |> put_in(["participants", "one", "connection", "service"], "other-service")
      |> put_in(["participants", "two", "connection", "caller_id", "number"], @first)

    assert {:ok, draft} = FlowAuthoring.save(ctx.actor, ctx.tenant, input, opts)

    assert [{"caller_id_incoming_unavailable", _}, {"caller_id_not_in_inventory", _}] =
             issues(draft.validation_errors)

    primary = snapshot.service.id
    assert_received {:inventory, ^primary, @first, nil}
    refute_received {:inventory, _, @first, nil}
  end

  test "incoming numbers resolve per published revision and the previously prepared leg stays pinned",
       ctx do
    Agent.update(ctx.inventory, fn _ -> MapSet.new([@first, @second]) end)

    prepared =
      for number <- [@first, @second] do
        assert {:ok, draft} =
                 FlowAuthoring.save(ctx.actor, ctx.tenant, phone_source(number), ctx.options)

        assert {:ok, published} = publish(ctx, draft)
        assert {:ok, call} = PreparedCallFactory.build(published, %{}, :telephony, ctx.options)
        call.plan.participants["one"].outbound_from
      end

    assert prepared == [@first, @second]
  end

  test "changing the incoming route moves future symbolic legs and preserves already prepared calls",
       ctx do
    Agent.update(ctx.inventory, fn _ -> MapSet.new([@first, @second]) end)

    assert {:ok, first} =
             FlowAuthoring.save(ctx.actor, ctx.tenant, phone_source(@first), ctx.options)

    assert {:ok, original} = publish(ctx, first)
    assert {:ok, prior_call} = PreparedCallFactory.build(original, %{}, :telephony, ctx.options)
    options = Keyword.merge(ctx.options, flow_id: first.flow_id, base_revision: first.revision)

    assert {:ok, updated} =
             FlowAuthoring.save(ctx.actor, ctx.tenant, phone_source(@second), options)

    assert updated.revision == first.revision + 1
    assert {:ok, published} = publish(ctx, updated)
    assert {:ok, next_call} = PreparedCallFactory.build(published, %{}, :telephony, ctx.options)
    assert prior_call.plan.participants["one"].outbound_from == @first
    assert next_call.plan.participants["one"].outbound_from == @second
  end

  test "outgoing flows can only use explicit staff numbers", ctx do
    source =
      source()
      |> Map.delete("incoming_call")
      |> Map.put("outgoing_call", %{"callee" => "caller", "handled_by" => "agent"})
      |> put_in(["participants", "caller", "connection"], %{
        "service" => "primary-phone",
        "mode" => "dial",
        "number" => "+15550001000"
      })
      |> put_in(["participants", "one", "connection", "caller_id"], %{"type" => "incoming_number"})

    Agent.update(ctx.inventory, fn _ -> MapSet.new([@first, @second]) end)
    assert {:ok, draft} = FlowAuthoring.save(ctx.actor, ctx.tenant, source, ctx.options)

    assert [
             {"caller_id_incoming_unavailable",
              ["participants", "one", "connection", "caller_id"]}
           ] = issues(draft.validation_errors)
  end

  test "duplicate numbers are checked once and a repeated page cursor is retryable", ctx do
    input = put_in(source(), ["participants", "two", "connection", "caller_id", "number"], @first)
    assert {:ok, draft} = FlowAuthoring.save(ctx.actor, ctx.tenant, input, ctx.options)
    assert length(draft.validation_errors) == 2
    assert_received {:inventory, _, @first, nil}
    assert_received {:inventory, _, @first, "second"}
    refute_received {:inventory, _, _, _}

    reader = fn _, _ -> {:ok, %{numbers: [], next_page: "loop"}} end

    assert {:error, %{code: :phone_numbers_unavailable, retryable: true}} =
             FlowAuthoring.save(
               ctx.actor,
               ctx.tenant,
               input,
               Keyword.put(ctx.options, :number_reader, reader)
             )
  end

  test "a service rebind after membership lookup prevents saving, publishing and preparing",
       ctx do
    {_, bindings} = ctx.options[:telephony_service_repository]
    service_key = {ctx.tenant, "primary-phone"}
    snapshot = Map.fetch!(bindings, service_key)

    swapped =
      Map.put(bindings, service_key, %{
        snapshot
        | service: %{snapshot.service | id: Vxpipe.Calls.PublicId.uuid()}
      })

    state = start_supervised!({Agent, fn -> bindings end}, id: :service_bindings)
    opts = Keyword.put(ctx.options, :telephony_service_repository, {__MODULE__, state})

    reader = fn _, %{search: number} ->
      Agent.update(state, fn _ -> swapped end)
      {:ok, %{numbers: [%{number: number}], next_page: nil}}
    end

    changed = Keyword.put(opts, :number_reader, reader)
    Agent.update(ctx.inventory, fn _ -> MapSet.new([@first, @second]) end)
    assert {:ok, draft} = FlowAuthoring.save(ctx.actor, ctx.tenant, source(), opts)

    assert {:ok, published} =
             FlowAuthoring.publish(ctx.actor, ctx.tenant, draft.flow_id, draft.revision, opts)

    for operation <- [
          fn -> FlowAuthoring.save(ctx.actor, ctx.tenant, source(), changed) end,
          fn ->
            FlowAuthoring.publish(ctx.actor, ctx.tenant, draft.flow_id, draft.revision, changed)
          end,
          fn -> PreparedCallFactory.build(published, %{}, :web, changed) end
        ] do
      Agent.update(state, fn _ -> bindings end)
      assert {:error, %{code: :provider_credential_unavailable}} = operation.()
    end
  end

  def resolve(state, tenant, name),
    do: TestTelephonyServiceRepository.resolve(Agent.get(state, & &1), tenant, name)

  def with_active(state, tenant, requirements, operation),
    do:
      TestTelephonyServiceRepository.with_active(
        Agent.get(state, & &1),
        tenant,
        requirements,
        operation
      )

  defp phone_source(number) do
    source()
    |> put_in(["participants", "caller", "connection"], %{
      "service" => "primary-phone",
      "mode" => "receive",
      "admission" => "start_call",
      "number" => number
    })
    |> put_in(["participants", "one", "connection", "caller_id"], %{"type" => "incoming_number"})
  end

  defp publish(ctx, draft),
    do: FlowAuthoring.publish(ctx.actor, ctx.tenant, draft.flow_id, draft.revision, ctx.options)

  defp issues(findings), do: Enum.map(findings, &{&1["code"], &1["details"]["path"]})

  defp source do
    staff = fn number ->
      %{
        "type" => "human",
        "connection" => %{
          "service" => "primary-phone",
          "mode" => "dial",
          "number" => "+15550001004",
          "caller_id" => %{"type" => "number", "number" => number}
        }
      }
    end

    %{
      "schema_version" => Vxpipe.CallEngine.FlowDefinition.schema_version(),
      "incoming_call" => %{"caller" => "caller", "handled_by" => "agent"},
      "defaults" => %{
        "model_type" => "llm",
        "capabilities" => %{
          "model_inference" => %{"provider" => "fixture", "model" => "test"},
          "speech_to_text" => %{"provider" => "morse", "model" => "morse"},
          "text_to_speech" => %{"provider" => "morse", "model" => "morse"}
        }
      },
      "participants" => %{
        "caller" => %{
          "type" => "human",
          "connection" => %{"service" => "web", "mode" => "receive", "admission" => "start_call"}
        },
        "agent" => %{"type" => "agent", "prompt" => "Help the caller."},
        "one" => staff.(@first),
        "two" => staff.(@second)
      }
    }
  end
end
