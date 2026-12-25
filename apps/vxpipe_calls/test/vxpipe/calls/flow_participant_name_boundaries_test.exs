defmodule Vxpipe.Calls.FlowParticipantNameBoundariesTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{Administration, Flows, TestMemoryRepository}

  setup do
    repository = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repository),
      flow_repository: TestMemoryRepository.flow_repository(repository),
      registries: %{host_tools: %{}}
    ]

    assert {:ok, tenant, _} =
             Administration.bootstrap_tenant("Name boundaries", [:admin], options)

    assert {:ok, other, _} = Administration.bootstrap_tenant("Other tenant", [:admin], options)

    options =
      Keyword.put(
        options,
        :telephony_service_repository,
        Vxpipe.Calls.TestTelephonyServiceRepository.repository([tenant, other])
      )

    [tenant: tenant, options: options]
  end

  test "authoring rejects duplicate and malformed effective names", %{
    tenant: tenant,
    options: options
  } do
    base = editable_input()

    duplicate =
      base
      |> put_in([:participants, "assistant", :name], "Billing desk")
      |> put_in([:participants, "helper"], %{
        type: "agent",
        prompt: "Help.",
        name: "Billing desk",
        transfers: []
      })

    assert {:error, %Vxpipe.CallEngine.Error{code: :invalid_flow} = error} =
             Flows.save(tenant.key, duplicate, options)

    assert error.details["path"] == ["participants", "assistant", "name"]

    fallback_conflict =
      base
      |> put_in([:participants, "assistant", :name], "helper")

    assert {:error, %Vxpipe.CallEngine.Error{code: :invalid_flow} = conflict} =
             Flows.save(tenant.key, fallback_conflict, options)

    assert conflict.details["path"] == ["participants", "assistant", "name"]

    malformed = [
      put_in(base, [:participants, "assistant", :name], 12),
      put_in(base, [:participants, "assistant", :name], ""),
      put_in(base, [:participants, "assistant", :name], "   "),
      put_in(base, [:participants, "assistant", :name], "Billing\ndesk"),
      put_in(base, [:participants, "assistant", :name], "Billing\tdesk"),
      put_in(base, [:participants, "assistant", :name], String.duplicate("a", 129)),
      put_in(base, [:participants, "assistant", :name], " Billing desk"),
      put_in(base, [:participants, "assistant", :name], "Billing desk "),
      put_in(base, [:participants, "assistant", :name], "é"),
      put_in(base, [:participants, "assistant", :name], nil)
    ]

    for source <- malformed do
      assert {:error, %Vxpipe.CallEngine.Error{code: :invalid_flow} = invalid} =
               Flows.save(tenant.key, source, options)

      assert invalid.details["path"] == ["participants", "assistant", "name"]
    end
  end

  test "authoring rejects unauthorized prompt mention targets", %{
    tenant: tenant,
    options: options
  } do
    prompt = "Transfer to @Billing desk."
    {start, len} = :binary.match(prompt, "@Billing desk")

    mentions = [
      %{
        "start" => start,
        "end" => start + len,
        "text" => "@Billing desk",
        "kind" => "participant",
        "participant_ref" => "billing"
      }
    ]

    # billing exists but is not an allowed transfer target for reception.
    unauthorized =
      editable_input()
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :prompt_mentions], mentions)
      |> put_in([:participants, "reception", :transfers], [])
      |> put_in([:participants, "billing"], %{type: "agent", prompt: "Help.", transfers: []})

    assert {:error, %Vxpipe.CallEngine.Error{code: :invalid_flow} = error} =
             Flows.save(tenant.key, unauthorized, options)

    assert error.details["path"] == ["participants", "reception", "prompt_mentions", "0"]

    unknown =
      editable_input()
      |> put_in([:participants, "reception", :prompt], prompt)
      |> put_in([:participants, "reception", :prompt_mentions], mentions)
      |> put_in([:participants, "reception", :transfers], ["missing"])

    assert {:error, %Vxpipe.CallEngine.Error{code: :invalid_flow}} =
             Flows.save(tenant.key, unknown, options)
  end

  test "historical sources reject names and mentions", %{tenant: tenant, options: options} do
    base = %{
      schema_version: "20261004.01",
      name: "Legacy",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{
        model_type: "llm",
        capabilities: %{model_inference: %{provider: "fixture", model: "test"}}
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "assistant" => %{type: "agent", prompt: "Help the caller.", transfers: []}
      }
    }

    assert {:error, %Vxpipe.CallEngine.Error{code: :invalid_flow} = schema_error} =
             Flows.save(tenant.key, base, options)

    assert schema_error.details["path"] == ["schema_version"]

    named = put_in(base, [:participants, "assistant", :name], "Billing desk")

    assert {:error, %Vxpipe.CallEngine.Error{code: :invalid_flow} = name_error} =
             Flows.save(tenant.key, named, options)

    assert name_error.details["path"] == ["schema_version"]

    mentioned =
      put_in(base, [:participants, "assistant", :prompt_mentions], [
        %{
          "start" => 0,
          "end" => 2,
          "text" => "@x",
          "kind" => "participant",
          "participant_ref" => "assistant"
        }
      ])

    assert {:error, %Vxpipe.CallEngine.Error{code: :invalid_flow} = mention_error} =
             Flows.save(tenant.key, mentioned, options)

    assert mention_error.details["path"] == ["schema_version"]
  end

  test "name-only draft preserves revision history, routes, guardrails, telephony and recording",
       %{tenant: tenant, options: options} do
    source =
      editable_input()
      |> Map.put(:incoming_call, %{caller: "caller", handled_by: "assistant"})
      |> Map.put(:media_policy, %{record_audio: true})
      |> put_in([:defaults, :capabilities], %{
        model_inference: %{provider: "fixture", model: "test"},
        text_to_speech: %{provider: "morse", model: "morse"},
        speech_to_text: %{provider: "morse", model: "morse"},
        decisions: %{provider: "fixture", model: "fixture"}
      })
      |> put_in([:participants, "phone"], %{
        type: "human",
        connection: %{
          service: "primary-phone",
          mode: "receive",
          admission: "start_call",
          number: "+15550001000"
        }
      })
      |> put_in([:participants, "assistant", :guardrails], %{
        before_turn: [%{question: "Is this about your account?", required_answer: "yes"}]
      })

    available = Keyword.put(options, :recording_available, true)
    assert {:ok, first} = Flows.save(tenant.key, source, available)
    assert {:ok, live} = Flows.publish(tenant.key, first.flow_id, first.revision, available)
    assert [route] = live.routes
    assert route.participant_ref == "caller"
    assert [telephony] = live.telephony_routes
    assert telephony.participant_ref == "phone"
    assert live.validation_warnings == []
    assert first.flow_definition["media_policy"] == %{"record_audio" => true}

    assert {:ok, resolved} =
             Flows.resolve_telephony_route(
               {:tenant, tenant.key},
               "primary-phone",
               "+15550001000",
               available
             )

    assert resolved.flow_revision == 1
    assert resolved.participant_ref == "phone"

    [guardrail_id] = guardrail_ids(first.flow_definition)
    first_digest = first.source_digest

    named =
      first.flow_definition
      |> put_in(["participants", "assistant", "name"], "Billing desk")
      |> put_in(["participants", "phone", "name"], "Front desk")

    assert {:ok, draft} =
             Flows.save(tenant.key, named, Keyword.put(available, :flow_id, first.flow_id))

    assert draft.revision == 2
    assert draft.published_at == nil
    assert map_size(draft.flow_definition["participants"]) == map_size(first.flow_definition["participants"])

    assert draft.flow_definition["participants"]["assistant"]["name"] == "Billing desk"
    assert draft.flow_definition["participants"]["phone"]["name"] == "Front desk"
    assert draft.flow_definition["participants"]["caller"] == first.flow_definition["participants"]["caller"]
    assert draft.flow_definition["media_policy"] == first.flow_definition["media_policy"]

    assert {:ok, old} = Flows.fetch(tenant.key, first.flow_id, 1, available)
    assert old.flow_definition == first.flow_definition
    assert old.source_digest == first_digest

    assert guardrail_ids(draft.flow_definition) == [guardrail_id]

    assert {:ok, current} = Flows.resolve_route(tenant.key, route.key, available)
    assert current.flow_revision == 1

    assert {:ok, published} =
             Flows.publish(tenant.key, draft.flow_id, draft.revision, available)

    assert [next_route] = published.routes
    assert next_route.participant_ref == route.participant_ref
    refute next_route.key == route.key

    assert [next_telephony] = published.telephony_routes
    assert next_telephony.participant_ref == "phone"
    assert next_telephony.service == telephony.service
    assert next_telephony.number == telephony.number
    assert published.validation_warnings == []

    assert {:ok, next_resolved} =
             Flows.resolve_telephony_route(
               {:tenant, tenant.key},
               "primary-phone",
               "+15550001000",
               available
             )

    assert next_resolved.flow_revision == 2
    assert next_resolved.participant_ref == "phone"
  end

  test "pinned plans keep compiled prompt after name-only publish", %{
    tenant: tenant,
    options: options
  } do
    assert {:ok, first} = Flows.save(tenant.key, editable_input(), options)
    assert {:ok, live} = Flows.publish(tenant.key, first.flow_id, 1, options)
    assert [route] = live.routes

    assert {:ok, pinned} = Vxpipe.Calls.PreparedCallFactory.build(first, %{}, :web, options)
    assert pinned.plan.flow_revision == 1
    assert pinned.plan.participants["assistant"].prompt == "Help the caller."

    named = put_in(first.flow_definition, ["participants", "assistant", "name"], "Billing desk")

    assert {:ok, draft} =
             Flows.save(tenant.key, named, Keyword.put(options, :flow_id, first.flow_id))

    assert {:ok, published} = Flows.publish(tenant.key, draft.flow_id, 2, options)
    assert [next_route] = published.routes
    assert next_route.participant_ref == route.participant_ref

    assert {:ok, stored_first} = Flows.fetch(tenant.key, first.flow_id, 1, options)
    assert {:ok, stored_second} = Flows.fetch(tenant.key, first.flow_id, 2, options)

    assert {:ok, first_plan} =
             Vxpipe.Calls.PreparedCallFactory.build(stored_first, %{}, :web, options)

    assert {:ok, second_plan} =
             Vxpipe.Calls.PreparedCallFactory.build(stored_second, %{}, :web, options)

    assert first_plan.plan.participants["assistant"].prompt ==
             second_plan.plan.participants["assistant"].prompt

    assert second_plan.plan.participants["assistant"].name == "Billing desk"
    assert first_plan.plan.participants["assistant"].name == nil

    # Reload the pinned historical revision after publication instead of
    # reasserting the original immutable local.
    assert {:ok, reloaded} = Flows.fetch(tenant.key, first.flow_id, 1, options)

    assert {:ok, reloaded_call} =
             Vxpipe.Calls.PreparedCallFactory.build(reloaded, %{}, :web, options)

    assert reloaded_call.flow_revision == 1
    assert reloaded_call.plan.participants["assistant"].prompt == "Help the caller."
    assert reloaded_call.plan.participants["assistant"].name == nil
  end

  defp editable_input do
    %{
      schema_version: "20261128.01",
      name: "Names",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          model_inference: %{provider: "fixture", model: "test"},
          text_to_speech: %{provider: "morse", model: "morse"},
          speech_to_text: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "assistant" => %{
          type: "agent",
          prompt: "Help the caller.",
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: []
        },
        "reception" => %{
          type: "agent",
          prompt: "Route the caller.",
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: []
        },
        "helper" => %{
          type: "agent",
          prompt: "Help with follow-ups.",
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: []
        }
      }
    }
  end

  defp guardrail_ids(source) do
    source
    |> get_in(["participants", "assistant", "guardrails", "before_turn"])
    |> List.wrap()
    |> Enum.map(& &1["id"])
  end
end
