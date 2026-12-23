---
title: Transfer to agents
description: Hand the caller to another AI agent or a staff member, with private briefings and recovery.
sidebar:
  order: 5
---

A transfer moves responsibility for the caller from one participant to another.
The destination can be another AI agent or a human staff member who joins from
the browser or a phone.

## Allow a transfer

An agent may transfer only to destinations explicitly allowed by its flow. Add
them to the agent's transfer tool, its **Transfers** list. The model then requests
a transfer with that tool; spoken text such as “I am transferring you” does not
perform it. A [keypad action](keypad-menus.md) can request the same transfer
without a tool call.

In flow JSON, the agent's `transfers` array lists the allowed participant keys.
Mention a destination in the prompt with `@` to bind it, as shown in
[prompt mentions](index.md#participant-names-and-prompt-mentions).

A transfer to a human destination requires a nonblank reason of at most 1,024
characters. Omit the reason for an agent destination. Agents with a dedicated TTS
voice can also pass an `announcement`, a short sentence the caller hears in the
current voice before the transfer; see [Calling tools](calling-tools.md#platform-tools).

[Guardrails](guardrails.md) can check a transfer before it starts with
**Before outgoing transfer** questions.

**Ring for** belongs to the staff member. **If unanswered** belongs to
[Entry](index.md#ring-a-staff-phone-first). If an agent transfers a call to
the librarian and nobody answers, the sending agent can offer to take a
message when the caller returns. Entry’s backup stays idle. The private
briefing and press-1 step still apply to screened phone transfers.

## What happens during a transfer

On an agent-handled phone call, Entry waits for the caller or outgoing callee to
connect and for the optional opening to finish. The caller hears the configured
agent transfer wait sound while the agent starts. Call details shows this first
transfer as **Entry: opening finished**.

An agent destination gets a fresh activation. Every transfer to an agent starts a
fresh conversation, including a return to an earlier agent. The destination
receives its own instructions and the [Call Variables](variables.md) sections it
can read.

A human destination can join through the browser or a configured phone service.
Private briefing and acceptance occur before the caller is connected to the
destination; a staff member called on a phone presses `1` to accept. Set the
staff leg's number and caller ID on its **Connection** tab, as described in
[Configuring telephony and models](telephony-and-models.md#incoming-and-outgoing-numbers).
A variable-driven transfer number must satisfy the declared schema and routing rules.

The caller remains in a controlled wait while the destination is prepared; choose
the wait sounds under [Opening audio](opening-audio.md#wait-sounds). A rejection,
timeout or failed destination can recover the original agent where the transfer
contract permits. Successful handoff retires the source activation, including its
live MCP resources.

## Private briefings

A human participant's **Private briefing**, in its **Connection** tab, is spoken
privately to the staff member before they join the caller. It is a standard
[Liquid](https://shopify.github.io/liquid/) template rendered with the call's
current variable values. Choose `{}` in the field to insert a variable such as
`{{ service_request.name }}`. Any declared call variable can be used, from any
section:

```liquid
Caller {{ service_request.name | default: "unknown" }} needs a callback about {{ service_request.reason }}.
```

An unset variable renders as empty text. Use the standard `default` filter for a
fallback; as in Liquid, it also replaces `false`. All standard tags and filters
are available except `render`. Saving checks that the template parses and that
every referenced variable is declared.

The spoken text starts with the transfer reason, followed by the rendered
briefing. A keypad transfer's reason names the key, such as “The caller pressed
6.” Rendered output is limited to 4096 bytes. If rendering fails or takes too
long, the staff member hears the transfer reason alone and the failure is
recorded with the call.

Each staff destination admitted by transfer needs a voice for its private
briefing. Set **Text-to-Speech** under **Call settings → Models**, or choose a
voice on the staff participant’s **Models** tab. The briefing uses the
destination’s voice; the caller-facing announcement uses the speaking agent’s voice.

## Inspect a transfer

Transfer rows in [Call details](../call-details.md#inspect-keypad-presses-transfers-and-variables)
show what triggered each transfer and whether it completed or failed.
