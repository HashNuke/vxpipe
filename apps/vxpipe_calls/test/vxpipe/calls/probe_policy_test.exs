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

  test "a human-only SIP probe needs a separate exact ordered staff grant", c do
    {:ok, call, _} = Calls.prepare_call(c.actor, c.route, %{}, c.options)
    account = "ba8bf3c6-824b-42ca-86c7-b89d6be83624"
    plan = call.plan
    caller = plan.participants["caller"]

    account_connection = %{
      caller.connection
      | service: "asterisk_" <> account,
        connection_type: "sip",
        sip_credential_id: account
    }

    caller = %{caller | connection: account_connection}

    phone = fn key, extension ->
      %{
        caller
        | flow_key: key,
          participant_id: key,
          connection: %{account_connection | mode: :dial, admission: :transfer, number: extension}
      }
    end

    entry = %{plan.participants["__entry__"] | transfers: ["desk", "backup"]}

    plan = %{
      plan
      | transport: :telephony,
        entry_receiver: "desk",
        phone_handler: %Vxpipe.CallEngine.Flow.PhoneHandler{fallback: "backup"},
        participants: %{
          "caller" => caller,
          "__entry__" => entry,
          "desk" => phone.("desk", "1002"),
          "backup" => phone.("backup", "1003")
        }
    }

    targets = for number <- ["1002", "1003"], do: %{"account" => account, "extension" => number}

    profile =
      Map.merge(c.profile, %{
        "participant" => account,
        "transport" => "sip",
        "sip_extension" => "2001",
        "sip_transfers" => targets
      })

    assert {:error, :probe_denied} = ProbePolicy.check(c.actor, account, plan, profile)
    grant = Map.put(profile, "sip_phone_entry", targets)
    assert :ok = ProbePolicy.check(c.actor, account, plan, grant)

    assert {:error, :probe_denied} =
             ProbePolicy.check(c.actor, account, plan, %{grant | "sip_extension" => ""})

    for invalid <- [
          Enum.reverse(targets),
          tl(targets),
          [],
          nil,
          targets ++ [%{"account" => account, "extension" => "1004"}]
        ] do
      assert {:error, :probe_denied} =
               ProbePolicy.check(c.actor, account, plan, %{
                 grant
                 | "sip_phone_entry" => invalid,
                   "sip_transfers" => invalid
               })

      assert {:error, :probe_denied} =
               ProbePolicy.check(
                 c.actor,
                 account,
                 plan,
                 Map.put(grant, "sip_phone_entry", invalid)
               )
    end

    for invalid <- [
          put_in(plan.participants["__entry__"].transfers, ["backup", "desk"]),
          put_in(plan.participants["desk"].connection.number, "1004"),
          put_in(plan.participants["desk"].participant_id, "backup"),
          put_in(plan.participants["desk"].participant_id, caller.participant_id),
          put_in(plan.participants["hidden"], %{}),
          put_in(plan.participants["hidden"], phone.("hidden", "1002")),
          %{plan | transport: :web},
          %{plan | phone_handler: nil}
        ] do
      assert {:error, :probe_denied} = ProbePolicy.check(c.actor, account, invalid, grant)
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
