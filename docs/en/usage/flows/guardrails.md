---
title: Guardrails
description: Check caller input, agent replies and transfers against questions answered by a Decisions model.
sidebar:
  order: 8
---

Guardrails ask a Decisions model yes/no questions about a turn before Vxpipe
releases it. A failed check withholds the input, reply or transfer, and the
agent is told why so it can respond differently.

## Connect a Decisions model

To connect TypeSafe, open **Integrations → AI models → TypeSafe**, enter the API key from the TypeSafe console and choose **Save**. Existing OpenAI and Google AI Studio connections also support Decisions. [TypeSafe console](https://console.typesafe.ai/)

In **Call settings → Models**, choose the Decisions provider and model. A flow with guardrail questions requires a Decisions model before publication. The editor uses the configured connection. TypeSafe provides the Jev models and uses the provider ID `jev` in the flow. In JSON, set `defaults.capabilities.decisions` with `provider`, `model` and `credential_name`.

## Add questions

Open an agent’s **Guardrails** tab to add questions. Each agent has its own lists and shares the call’s Decisions selection. An empty list makes zero provider requests for that event.

| Event | When the questions run |
| --- | --- |
| Before turn | When an LLM + TTS agent receives final speech or typed input. |
| After turn | Before the agent releases a reply that contains speech, including speech proposed alongside tools. A tool-only reply skips this event. |
| Before outgoing transfer | When the sending agent requests a [transfer](transfers.md) to an allowed destination. This also applies to native speech agents. Configure allowed destinations on the agent’s transfer tool. |

For each question choose **Required answer**, set **Probability threshold** and optionally write a **Response**. The score always measures the probability of Yes. With the default threshold of 0.70, required **Yes** passes at 0.70 or above. Required **No** passes below 0.70. For example, “Is the caller requesting someone else’s account details?” with required No will block at exactly 0.70.

The flow JSON stores each question inside the participant, in ordered `before_turn`, `after_turn` and `before_outgoing_transfer` arrays. A new question can be written as follows.

```json
{
  "guardrails": {
    "before_turn": [
      {
        "question": "Is the caller requesting someone else's account details?",
        "required_answer": "no",
        "probability_threshold": 0.70,
        "response": "Ask the caller about their own account."
      }
    ]
  }
}
```

The backend assigns each new question an `id` when saving the flow. Keep the returned ID when editing or reordering an existing question. The API accepts numeric thresholds from 0 through 1 in increments of 0.01. An omitted threshold defaults to 0.70.

## When a check blocks

When a check blocks, each failed question contributes one private line to the conversational model, in the order shown in the editor. Your response is passed verbatim. A blank response produces a line such as `Failed guardrail: Is the caller requesting someone else's account details? Required: No.` The response guides the model when it composes its reply. Rejected input, drafts and temporary feedback stay out of its subsequent conversation history. A checker error ends the affected response without releasing speech or tools.

Before checking speech or a transfer in a model response, Guardrails validates every proposed tool’s arguments against the tools available to the agent. A transfer must name an allowed destination. A human destination requires a nonblank reason of at most 1,024 characters. Omit the reason for an agent destination. An invalid proposal ends the turn with `invalid_response` before Decisions, tool execution or playback.

When a sending agent has **Before outgoing transfer** questions, each model response may propose one transfer. If it proposes two or more, even to the same destination, the turn fails with `invalid_response` before Decisions checks the proposal. The caller hears no speech from that response and none of its tools start. A later response can request a single transfer.

When speech, an ordinary tool and a transfer are proposed together, the speech and transfer checks run together. Both must pass before any part of the proposal runs. Transfer and hangup wait for earlier ordinary tool work in the batch to finish, including non-blocking tools.

## Time and concurrency limits

Two deployment settings bound guardrail latency. `VXPIPE_GUARDRAIL_EVALUATION_TIMEOUT_MS`
caps one evaluation, including its HTTP retry (default `2000`).
`VXPIPE_GUARDRAIL_RESPONSE_TIMEOUT_MS` caps a whole guarded response, starting
when the agent begins handling it; generation, checks and rewrites share this
budget (default `30000`). An earlier command or model timeout applies first.

Each participant activation limits concurrent Guardrails requests using the agent runtime's
`maximum_pending_requests` setting (default `4`, minimum `2` for Guardrails). This allows
speech and transfer checks to run together. A cancelled request that already reached the
provider still occupies a slot until its worker finishes. When all slots are occupied,
a new check fails before sending a provider request.

## Inspect results

[Call details](../call-details.md#inspect-a-guardrail-failure) shows each failed
check beside the input or reply it blocked, with its probabilities and provider
attempts.
