defmodule Vxpipe.Calls.FlowKeySequenceTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{Administration, Flows, TestMemoryRepository}

  setup do
    repository = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repository),
      flow_repository: TestMemoryRepository.flow_repository(repository),
      registries: %{host_tools: %{}}
    ]

    assert {:ok, tenant, _} = Administration.bootstrap_tenant("Sequence", [:admin], options)

    [tenant: tenant, options: options]
  end

  test "two independent new flows may both start at p1", %{tenant: tenant, options: options} do
    assert {:ok, first} = Flows.save(tenant.key, new_flow_source(1), options)
    assert {:ok, second} = Flows.save(tenant.key, new_flow_source(1), options)

    assert first.flow_id != second.flow_id
    assert first.flow_definition["participant_key_sequence"] == 1
  end

  test "only a positive integer matching an existing revision can identify the save base", ctx do
    source = new_flow_source(1)

    assert {:error, :revision_conflict} =
             Flows.save(ctx.tenant.key, source, Keyword.put(ctx.options, :base_revision, 0))

    assert {:ok, first} = Flows.save(ctx.tenant.key, source, ctx.options)
    options = Keyword.put(ctx.options, :flow_id, first.flow_id)

    for base <- [1.0, nil, "1", 0] do
      assert {:error, :revision_conflict} =
               Flows.save(ctx.tenant.key, source, Keyword.put(options, :base_revision, base))
    end
  end

  test "unrelated save preserves the prior watermark when omitted", %{
    tenant: tenant,
    options: options
  } do
    assert {:ok, first} = Flows.save(tenant.key, new_flow_source(2), options)
    update = options |> Keyword.put(:flow_id, first.flow_id) |> Keyword.put(:base_revision, 1)

    renamed =
      put_in(first.flow_definition, ["participants", "assistant", "prompt"], "Help the caller twice.")

    # Omit the watermark like an old writer; server preserves it.
    renamed = Map.delete(renamed, "participant_key_sequence")

    assert {:ok, second} = Flows.save(tenant.key, renamed, update)
    assert second.revision == 2
    assert second.flow_definition["participant_key_sequence"] == 2
  end

  test "rejects decreases and restoring an old source", %{tenant: tenant, options: options} do
    assert {:ok, first} = Flows.save(tenant.key, new_flow_source(3), options)
    update = options |> Keyword.put(:flow_id, first.flow_id) |> Keyword.put(:base_revision, 1)

    decreased = Map.put(first.flow_definition, "participant_key_sequence", 2)

    assert {:error, %{details: %{"path" => ["participant_key_sequence"]}}} =
             Flows.save(tenant.key, decreased, update)

    assert {:error, :not_found} = Flows.fetch(tenant.key, first.flow_id, 2, options)
  end

  test "rejects reuse of a retired generated number", %{tenant: tenant, options: options} do
    assert {:ok, first} = Flows.save(tenant.key, new_flow_source(3), options)

    # Delete p2 on revision 2, keeping the watermark.
    without_p2 =
      first.flow_definition
      |> update_in(["participants"], &Map.delete(&1, "p2"))
      |> Map.put("participant_key_sequence", 3)

    assert {:ok, second} =
             Flows.save(
               tenant.key,
               without_p2,
               options |> Keyword.put(:flow_id, first.flow_id) |> Keyword.put(:base_revision, 1)
             )

    assert second.flow_definition["participant_key_sequence"] == 3

    # Reintroducing p2 is reuse of a retired number.
    reused = put_in(second.flow_definition, ["participants", "p2"], agent())

    assert {:error, %{details: %{"path" => ["participants", "p2"]}}} =
             Flows.save(
               tenant.key,
               reused,
               options |> Keyword.put(:flow_id, first.flow_id) |> Keyword.put(:base_revision, 2)
             )
  end

  test "requires a fresh base revision for numbered allocation and never silently retries", %{
    tenant: tenant,
    options: options
  } do
    assert {:ok, first} = Flows.save(tenant.key, new_flow_source(1), options)
    base = options |> Keyword.put(:flow_id, first.flow_id)

    introduced =
      first.flow_definition
      |> put_in(["participants", "p2"], agent())
      |> Map.put("participant_key_sequence", 2)

    # Missing base is a conflict, not a silent retry.
    assert {:error, :revision_conflict} = Flows.save(tenant.key, introduced, base)
    assert {:error, :not_found} = Flows.fetch(tenant.key, first.flow_id, 2, options)

    # Stale base is also a conflict.
    assert {:error, :revision_conflict} =
             Flows.save(tenant.key, introduced, Keyword.put(base, :base_revision, 99))

    # Fresh base succeeds.
    assert {:ok, second} =
             Flows.save(tenant.key, introduced, Keyword.put(base, :base_revision, 1))

    assert second.revision == 2

    # A second writer still on base 1 must not silently rebase onto revision 2.
    introduced_p3 =
      second.flow_definition
      |> put_in(["participants", "p3"], agent())
      |> Map.put("participant_key_sequence", 3)

    assert {:error, :revision_conflict} =
             Flows.save(tenant.key, introduced_p3, Keyword.put(base, :base_revision, 1))

    assert {:error, :not_found} = Flows.fetch(tenant.key, first.flow_id, 3, options)
  end

  test "legacy bootstrap uses occupied refs and the greatest saved number", %{
    tenant: tenant,
    options: options
  } do
    # Legacy flow without a watermark but with an occupied p3.
    legacy = legacy_source()
    assert {:ok, first} = Flows.save(tenant.key, legacy, options)
    assert first.flow_definition["participant_key_sequence"] == nil

    # First numbered allocation bootstraps to the occupied high-water mark.
    allocated =
      first.flow_definition
      |> put_in(["participants", "p4"], agent())
      |> Map.put("participant_key_sequence", 4)

    assert {:ok, second} =
             Flows.save(
               tenant.key,
               allocated,
               options |> Keyword.put(:flow_id, first.flow_id) |> Keyword.put(:base_revision, 1)
             )

    assert second.flow_definition["participant_key_sequence"] == 4

    # Deleting the highest key keeps the watermark for the next allocation.
    deleted = update_in(second.flow_definition, ["participants"], &Map.delete(&1, "p4"))

    assert {:ok, third} =
             Flows.save(
               tenant.key,
               deleted,
               options |> Keyword.put(:flow_id, first.flow_id) |> Keyword.put(:base_revision, 2)
             )

    assert third.flow_definition["participant_key_sequence"] == 4
  end

  test "rejects explicit null, below-occupied and historical watermarks", %{
    tenant: tenant,
    options: options
  } do
    assert {:ok, first} = Flows.save(tenant.key, new_flow_source(2), options)
    update = options |> Keyword.put(:flow_id, first.flow_id) |> Keyword.put(:base_revision, 1)

    explicit_null = Map.put(first.flow_definition, "participant_key_sequence", nil)

    assert {:error, %{details: %{"path" => ["participant_key_sequence"]}}} =
             Flows.save(tenant.key, explicit_null, update)

    below_occupied =
      first.flow_definition
      |> put_in(["participants", "p5"], agent())
      |> Map.put("participant_key_sequence", 3)

    assert {:error, %{details: %{"path" => ["participant_key_sequence"]}}} =
             Flows.save(tenant.key, below_occupied, update)

    historical =
      first.flow_definition
      |> Map.put("schema_version", "20261004.01")
      |> Map.put("participant_key_sequence", 2)

    assert {:error, %{details: %{"path" => ["schema_version"]}}} =
             Flows.save(tenant.key, historical, update)

    assert {:error, :not_found} = Flows.fetch(tenant.key, first.flow_id, 2, options)

    # Archived allocation floor: seed immutable history directly instead of
    # attempting an invalid old write.
    {TestMemoryRepository, repository} = options[:flow_repository]

    archived_source =
      first.flow_definition
      |> put_in(["participants", "p9"], agent())
      |> Map.put("participant_key_sequence", 9)

    archived = %{first | flow_definition: archived_source, revision: 2, routes: []}

    assert {:ok, _} =
             TestMemoryRepository.insert_revision(repository, tenant.key, archived, [])

    decreased_history =
      archived_source
      |> update_in(["participants"], &Map.delete(&1, "p9"))
      |> Map.put("participant_key_sequence", 3)

    assert {:error, %{details: %{"path" => ["participant_key_sequence"], "reason" => reason}}} =
             Flows.save(
               tenant.key,
               decreased_history,
               options |> Keyword.put(:flow_id, first.flow_id) |> Keyword.put(:base_revision, 2)
             )

    assert reason == "must not decrease below 9"

    assert {:error, :not_found} = Flows.fetch(tenant.key, first.flow_id, 3, options)

    corrected =
      archived_source
      |> update_in(["participants"], &Map.delete(&1, "p9"))
      |> Map.put("participant_key_sequence", 9)

    assert {:ok, third} =
             Flows.save(
               tenant.key,
               corrected,
               options |> Keyword.put(:flow_id, first.flow_id) |> Keyword.put(:base_revision, 2)
             )

    assert third.revision == 3
    assert third.flow_definition["participant_key_sequence"] == 9
    refute Map.has_key?(third.flow_definition["participants"], "p9")
  end

  test "ordinary no-base edit re-reads the winner instead of rolling back", %{
    tenant: tenant,
    options: options
  } do
    assert {:ok, first} = Flows.save(tenant.key, new_flow_source(1), options)

    winner_source =
      first.flow_definition
      |> put_in(["participants", "p2"], agent())
      |> Map.put("participant_key_sequence", 2)

    assert {:ok, _winner} =
             Flows.save(
               tenant.key,
               winner_source,
               options |> Keyword.put(:flow_id, first.flow_id) |> Keyword.put(:base_revision, 1)
             )

    # Old client without a base renames; retry must preserve the new watermark.
    renamed =
      first.flow_definition
      |> Map.delete("participant_key_sequence")
      |> put_in(["participants", "assistant", "prompt"], String.duplicate("Help. ", 20))

    without_base = Keyword.put(options, :flow_id, first.flow_id)
    assert {:error, :revision_conflict} = Flows.save(tenant.key, renamed, without_base)

    colliding = put_in(winner_source, ["participants", "p2", "name"], "Different agent")
    assert {:error, :revision_conflict} = Flows.save(tenant.key, colliding, without_base)

    unrelated =
      winner_source |> Map.delete("participant_key_sequence") |> Map.put("name", "New title")

    assert {:ok, updated} = Flows.save(tenant.key, unrelated, without_base)
    assert updated.revision == 3
    assert updated.flow_definition["participant_key_sequence"] == 2
    assert updated.flow_definition["participants"]["p2"] == winner_source["participants"]["p2"]
  end

  defp base_source do
    %{
      "schema_version" => "20261128.01",
      "incoming_call" => %{"caller" => "caller", "handled_by" => "assistant"},
      "participants" => %{
        "caller" => human(),
        "assistant" => agent()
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

  defp new_flow_source(sequence) do
    base_source()
    |> put_in(["participants", "p1"], agent())
    |> Map.put("participant_key_sequence", sequence)
  end

  defp legacy_source do
    %{
      "schema_version" => "20261128.01",
      "incoming_call" => %{"caller" => "caller", "handled_by" => "assistant"},
      "participants" => %{"caller" => human(), "p3" => agent(), "assistant" => agent()},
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

  defp human do
    %{
      "type" => "human",
      "connection" => %{"service" => "web", "mode" => "receive", "admission" => "start_call"}
    }
  end

  defp agent,
    do: %{
      "type" => "agent",
      "prompt" =>
        "Help the caller with a sufficiently long prompt of more than one hundred characters to satisfy validation rules for testing."
    }
end
