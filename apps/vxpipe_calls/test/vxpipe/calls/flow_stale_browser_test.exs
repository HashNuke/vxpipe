defmodule Vxpipe.Calls.FlowStaleBrowserTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{
    Administration,
    FlowAuthoring,
    FlowRevision,
    Flows,
    Principal,
    TestGuardrailRevisionRepository,
    TestMemoryRepository
  }

  alias Vxpipe.Identity.Principal, as: UserPrincipal

  setup do
    repository = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repository),
      flow_repository: TestMemoryRepository.flow_repository(repository),
      registries: %{host_tools: %{}}
    ]

    assert {:ok, tenant, _} = Administration.bootstrap_tenant("Stale browser", [:admin], options)

    [tenant: tenant, options: options, repository: repository]
  end

  test "legacy browser update fails closed over qualified participant bindings", ctx do
    assert {:ok, first} = Flows.save(ctx.tenant.key, base_source(), browser(ctx.options))
    store_revision(ctx, first.flow_id, qualified_source(first.flow_definition), 2)

    edit =
      put_in(first.flow_definition, ["participants", "assistant", "prompt"], extended_prompt())

    assert {:error, :revision_conflict} =
             Flows.save(ctx.tenant.key, edit, update(browser(ctx.options), first.flow_id, 2))

    assert {:error, :not_found} = Flows.fetch(ctx.tenant.key, first.flow_id, 3, ctx.options)
  end

  test "legacy browser update fails closed over bound tool occurrences", ctx do
    assert {:ok, first} = Flows.save(ctx.tenant.key, base_source(), browser(ctx.options))
    store_revision(ctx, first.flow_id, tool_source(first.flow_definition), 2)

    edit = Map.put(first.flow_definition, "name", "Legacy browser title")

    assert {:error, :revision_conflict} =
             Flows.save(ctx.tenant.key, edit, update(browser(ctx.options), first.flow_id, 2))

    assert {:error, :not_found} = Flows.fetch(ctx.tenant.key, first.flow_id, 3, ctx.options)
  end

  test "modern browser signal may intentionally unbind typed mentions", ctx do
    assert {:ok, first} = Flows.save(ctx.tenant.key, base_source(), modern(ctx.options))
    store_revision(ctx, first.flow_id, qualified_source(first.flow_definition), 2)

    unbound = put_in(first.flow_definition, ["participants", "assistant", "prompt"], extended_prompt())

    assert {:ok, third} =
             Flows.save(ctx.tenant.key, unbound, update(modern(ctx.options), first.flow_id, 2))

    assert third.revision == 3
    assert get_in(third.flow_definition, ["participants", "assistant", "prompt_mentions"]) == nil
  end

  test "raw external authors save over typed bindings without a signal", ctx do
    assert {:ok, first} = Flows.save(ctx.tenant.key, base_source(), ctx.options)
    store_revision(ctx, first.flow_id, qualified_source(first.flow_definition), 2)

    edit = Map.put(first.flow_definition, "name", "Raw author title")

    assert {:ok, third} =
             Flows.save(ctx.tenant.key, edit, update(ctx.options, first.flow_id, 2))

    assert third.revision == 3
  end

  test "legacy browser still saves over legacy-only mentions", ctx do
    assert {:ok, first} = Flows.save(ctx.tenant.key, base_source(), browser(ctx.options))
    store_revision(ctx, first.flow_id, legacy_mention_source(first.flow_definition), 2)

    edit = Map.put(first.flow_definition, "name", "Legacy mention title")

    assert {:ok, third} =
             Flows.save(ctx.tenant.key, edit, update(browser(ctx.options), first.flow_id, 2))

    assert third.revision == 3
  end

  test "stale base-less browser save does not rebase over a typed winner", ctx do
    assert {:ok, first} = Flows.save(ctx.tenant.key, base_source(), browser(ctx.options))
    store_revision(ctx, first.flow_id, qualified_source(first.flow_definition), 2)

    stale = Map.put(first.flow_definition, "name", "Stale browser title")

    assert {:error, :revision_conflict} =
             Flows.save(
               ctx.tenant.key,
               stale,
               Keyword.put(browser(ctx.options), :flow_id, first.flow_id)
             )

    assert {:error, :not_found} = Flows.fetch(ctx.tenant.key, first.flow_id, 3, ctx.options)
  end

  test "stale browser retry refuses a concurrent typed winner", ctx do
    assert {:ok, first} = Flows.save(ctx.tenant.key, base_source(), browser(ctx.options))
    winner = typed_winner_source(first.flow_definition)

    reads = :atomics.new(1, [])

    retry_repository =
      {TestGuardrailRevisionRepository,
       %{
         agent: ctx.repository,
         after_read: fn ->
           if :atomics.add_get(reads, 1, 1) == 1 do
             assert {:ok, %{revision: 2}} =
                      Flows.save(
                        ctx.tenant.key,
                        winner,
                        update(ctx.options, first.flow_id, 1)
                      )
           end
         end
       }}

    stale_options =
      Keyword.merge(browser(ctx.options),
        flow_id: first.flow_id,
        flow_repository: retry_repository
      )

    assert {:error, :revision_conflict} =
             Flows.save(ctx.tenant.key, Map.put(first.flow_definition, "name", "Loser"), stale_options)

    assert :atomics.get(reads, 1) == 2
    assert {:error, :not_found} = Flows.fetch(ctx.tenant.key, first.flow_id, 3, ctx.options)
  end

  test "malformed browser marker saves as raw external author", ctx do
    assert {:ok, first} = Flows.save(ctx.tenant.key, base_source(), browser(ctx.options))
    winner = typed_winner_source(first.flow_definition)

    assert {:ok, %{revision: 2}} =
             Flows.save(ctx.tenant.key, winner, update(ctx.options, first.flow_id, 1))

    malformed =
      Keyword.merge(ctx.options,
        flow_id: first.flow_id,
        base_revision: 2,
        browser_authoring: "true"
      )

    assert {:ok, third} =
             Flows.save(
               ctx.tenant.key,
               Map.put(winner, "name", "Malformed marker title"),
               malformed
             )

    assert third.revision == 3
  end

  test "malformed modern signal still fails closed over typed bindings", ctx do
    assert {:ok, first} = Flows.save(ctx.tenant.key, base_source(), browser(ctx.options))
    winner = typed_winner_source(first.flow_definition)

    assert {:ok, %{revision: 2}} =
             Flows.save(ctx.tenant.key, winner, update(ctx.options, first.flow_id, 1))

    malformed =
      Keyword.merge(browser(ctx.options),
        flow_id: first.flow_id,
        base_revision: 2,
        prompt_mentions_version: 1.0
      )

    assert {:error, :revision_conflict} =
             Flows.save(
               ctx.tenant.key,
               Map.put(first.flow_definition, "name", "Malformed version title"),
               malformed
             )

    assert {:error, :not_found} = Flows.fetch(ctx.tenant.key, first.flow_id, 3, ctx.options)
  end

  test "browser creation without a predecessor needs no signal", ctx do
    assert {:ok, first} = Flows.save(ctx.tenant.key, base_source(), browser(ctx.options))
    assert first.revision == 1
  end

  test "only browser sessions are treated as stale-browser authors", ctx do
    browser = browser_principal(ctx.tenant.key)
    oauth = oauth_principal(ctx.tenant.key)

    api_key = %Principal{
      tenant_key: ctx.tenant.key,
      api_key_id: "key",
      scopes: MapSet.new([:admin])
    }

    assert {:ok, first} = FlowAuthoring.save(browser, ctx.tenant.key, base_source(), ctx.options)
    store_revision(ctx, first.flow_id, qualified_source(first.flow_definition), 2)

    edit = Map.put(first.flow_definition, "name", "Legacy edit")
    update = ctx.options |> Keyword.put(:flow_id, first.flow_id) |> Keyword.put(:base_revision, 2)

    assert {:error, :revision_conflict} =
             FlowAuthoring.save(browser, ctx.tenant.key, edit, update)

    assert {:ok, third} = FlowAuthoring.save(oauth, ctx.tenant.key, edit, update)
    assert third.revision == 3

    assert {:ok, fourth} =
             FlowAuthoring.save(
               api_key,
               ctx.tenant.key,
               edit,
               Keyword.put(update, :base_revision, 3)
             )

    assert fourth.revision == 4

    modern_update =
      ctx.options
      |> Keyword.put(:flow_id, first.flow_id)
      |> Keyword.put(:base_revision, 4)
      |> Keyword.put(:prompt_mentions_version, 1)

    assert {:ok, fifth} = FlowAuthoring.save(browser, ctx.tenant.key, edit, modern_update)
    assert fifth.revision == 5
  end

  defp browser(options), do: Keyword.put(options, :browser_authoring, true)

  defp modern(options),
    do: options |> browser() |> Keyword.put(:prompt_mentions_version, 1)

  defp update(options, flow_id, base),
    do: options |> Keyword.put(:flow_id, flow_id) |> Keyword.put(:base_revision, base)

  defp typed_winner_source(base) do
    prompt = extended_prompt() <> " Use @tool:transfer to reach @participant:desk."
    {tool_start, tool_length} = :binary.match(prompt, "@tool:transfer")
    {participant_start, participant_length} = :binary.match(prompt, "@participant:desk")

    assistant =
      base["participants"]["assistant"]
      |> Map.put("transfers", ["desk"])
      |> Map.put("prompt", prompt)
      |> Map.put("prompt_mentions", [
        %{
          "start" => tool_start,
          "end" => tool_start + tool_length,
          "text" => "@tool:transfer",
          "kind" => "tool",
          "tool_ref" => "transfer",
          "target" => %{"type" => "participant_transfer"}
        },
        %{
          "start" => participant_start,
          "end" => participant_start + participant_length,
          "text" => "@participant:desk",
          "kind" => "participant",
          "syntax" => "qualified",
          "participant_ref" => "desk"
        }
      ])

    base
    |> put_in(["participants", "assistant"], assistant)
    |> put_in(["participants", "desk"], %{
      "type" => "agent",
      "prompt" => extended_prompt(),
      "transfers" => []
    })
  end

  defp store_revision(ctx, flow_id, source, revision_number) do
    stored = %FlowRevision{
      tenant_key: ctx.tenant.key,
      flow_id: flow_id,
      revision: revision_number,
      schema_version: source["schema_version"],
      flow_definition: source,
      source_digest: "typed-predecessor",
      compiled_metadata: %{},
      validation_errors: [],
      validation_warnings: [],
      routes: [],
      telephony_routes: [],
      published_at: nil,
      inserted_at: DateTime.utc_now()
    }

    assert {:ok, _} =
             TestMemoryRepository.insert_revision(ctx.repository, ctx.tenant.key, stored, [])
  end

  defp browser_principal(tenant_key) do
    %UserPrincipal{
      user_public_id: "11111111-1111-4111-8111-111111111111",
      session_public_id: "22222222-2222-4222-8222-222222222222",
      account_kind: :member,
      credential_kind: :browser_session,
      grants: MapSet.new(["flows.read", "flows.write"]),
      assigned_tenants: %{tenant_key => :read_write},
      all_tenant_actions: MapSet.new(),
      delegation: nil
    }
  end

  defp oauth_principal(tenant_key) do
    %UserPrincipal{
      user_public_id: "11111111-1111-4111-8111-111111111111",
      session_public_id: nil,
      oauth_grant_public_id: "33333333-3333-4333-8333-333333333333",
      account_kind: :member,
      credential_kind: :oauth,
      grants: MapSet.new(["flows.read", "flows.write"]),
      assigned_tenants: %{tenant_key => :read_write},
      all_tenant_actions: MapSet.new(),
      delegation: %{
        assigned_tenants: %{tenant_key => :read_write},
        all_tenant_actions: MapSet.new()
      }
    }
  end

  defp base_source do
    %{
      "schema_version" => "20261128.01",
      "incoming_call" => %{"caller" => "caller", "handled_by" => "assistant"},
      "participants" => %{
        "caller" => %{
          "type" => "human",
          "connection" => %{"service" => "web", "mode" => "receive", "admission" => "start_call"}
        },
        "assistant" => %{"type" => "agent", "prompt" => extended_prompt()}
      },
      "defaults" => %{
        "model_type" => "llm",
        "capabilities" => %{
          "model_inference" => %{"provider" => "fixture", "model" => "test"},
          "text_to_speech" => %{"provider" => "morse", "model" => "morse"},
          "speech_to_text" => %{"provider" => "morse", "model" => "morse"}
        }
      }
    }
  end

  defp extended_prompt,
    do:
      "Help the caller with a sufficiently long prompt of more than one hundred characters to satisfy validation rules for testing."

  defp qualified_source(source) do
    put_in(source, ["participants", "assistant", "prompt_mentions"], [
      %{
        "start" => 0,
        "end" => 15,
        "text" => "@participant:p5",
        "kind" => "participant",
        "syntax" => "qualified",
        "participant_ref" => "p5"
      }
    ])
  end

  defp tool_source(source) do
    put_in(source, ["participants", "assistant", "prompt_mentions"], [
      %{
        "start" => 0,
        "end" => 14,
        "text" => "@tool:transfer",
        "kind" => "tool",
        "tool_ref" => "transfer",
        "target" => %{"type" => "participant_transfer"}
      }
    ])
  end

  defp legacy_mention_source(source) do
    put_in(source, ["participants", "assistant", "prompt_mentions"], [
      %{
        "start" => 12,
        "end" => 25,
        "text" => "@Billing desk",
        "kind" => "participant",
        "participant_ref" => "assistant"
      }
    ])
  end
end
