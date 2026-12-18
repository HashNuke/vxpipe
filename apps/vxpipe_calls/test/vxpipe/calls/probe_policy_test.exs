defmodule Vxpipe.Calls.ProbePolicyTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls
  alias Vxpipe.Calls.{ProbePolicy, TestMemoryRepository}

  setup do
    repository = start_supervised!(TestMemoryRepository)

    options = [
      credential_repository: TestMemoryRepository.credential_repository(repository),
      flow_repository: TestMemoryRepository.flow_repository(repository),
      call_repository: TestMemoryRepository.call_repository(repository),
      registries: %{host_tools: %{}}
    ]

    {:ok, tenant, key} = Calls.bootstrap_tenant("Probe", [:calls], options)
    {:ok, principal} = Calls.authenticate(tenant.key, key.secret, :calls, options)
    {:ok, draft} = Calls.save_flow(tenant.key, source(), options)
    {:ok, flow} = Calls.publish_flow(tenant.key, draft.flow_id, 1, options)
    [route] = flow.routes

    profile = %{
      "tenant" => tenant.key,
      "api_key_id" => principal.api_key_id,
      "participant" => route.key,
      "flow_id" => flow.flow_id,
      "revision" => 1,
      "voice_id" => "library",
      "transcription" => true,
      "recording" => false
    }

    [options: options, profile: profile, actor: principal, route: route.key, flow: flow]
  end

  test "only an approved pinned plan can be stored, capped, without further joins", c do
    options = Keyword.put(c.options, :diagnostic_profile, Map.put(c.profile, "revision", 2))
    assert {:error, :probe_denied} = Calls.prepare_call(c.actor, c.route, %{}, options)
    assert {:ok, ordinary, _} = Calls.prepare_call(c.actor, c.route, %{}, c.options)
    refute ProbePolicy.probe?(ordinary)
    options = Keyword.put(c.options, :diagnostic_profile, c.profile)
    assert {:ok, call, token} = Calls.prepare_call(c.actor, c.route, %{}, options)
    assert ProbePolicy.probe?(call)
    assert call.plan.max_duration_ms <= 180_000
    assert {:error, :probe_denied} = Calls.issue_join_token(c.actor, call.id, c.route, options)

    assert {:error, :probe_denied} =
             Calls.issue_call_join_token(c.actor, c.actor.tenant_key, call.id, nil, options)

    scope = %{tenant_key: c.actor.tenant_key, call_id: call.id, participant_key: c.route}
    assert {:ok, claim} = Calls.claim_join_token(token.secret, scope, options)
    assert ProbePolicy.probe?(claim.call)
  end

  test "rejects other principals, substituted participants and hidden or unsafe destinations",
       c do
    {:ok, call, _} = Calls.prepare_call(c.actor, c.route, %{}, c.options)

    for {field, value} <- [
          {"tenant", "foreign"},
          {"api_key_id", "foreign"},
          {"participant", "foreign"},
          {"flow_id", "foreign"},
          {"transcription", false}
        ] do
      profile = Map.put(c.profile, field, value)
      assert {:error, :probe_denied} = ProbePolicy.check(c.actor, c.route, call.plan, profile)
    end

    plan = call.plan
    assistant = Map.fetch!(plan.participants, "assistant")

    for unsafe <- [
          %{assistant | tools: %{"pay" => %{type: :host}}},
          %{assistant | tools: %{"unsafe" => %{type: :mcp, remote: %{}}}},
          %{assistant | transfers: ["hidden"]},
          %{assistant | kind: :human}
        ] do
      changed = %{plan | participants: Map.put(plan.participants, "assistant", unsafe)}
      assert {:error, :probe_denied} = ProbePolicy.check(c.actor, c.route, changed, c.profile)
    end
  end

  defp source do
    %{
      schema_version: "20261128.01",
      name: "Diagnostic",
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
        }
      }
    }
  end
end
