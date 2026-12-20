---
title: In-call data requests
description: Ask a webhook for a decision during a call and require success before a transfer.
sidebar:
  order: 4.5
---

Use `data_request` when an agent needs an answer from another system before
continuing. For example, Intake can ask your CRM to verify the caller before
transferring them to Billing. Both LLM agents with a voice and speech-to-speech
agents can use this tool.

## Set up Intake

1. In [Variables](variables.md), create a section named `crm_info`. Add
   `acquired` as a nullable boolean and `customer_id` as a string. Leave
   `acquired` unset. Give Intake **Read** access in its **Data** tab.
   No participant can have write access to this section. Put answers the
   agent collects in a separate section.
2. Give Intake **Read** access to any other sections the receiver needs,
   such as `customer` for `customer.tier`. Keep unrelated data
   in separate sections.
3. Select Intake. Open **Tools → Add tool**, search for `data_request` and
   choose the built-in tool. Type your HTTPS endpoint in **Webhook URL**.
   Under **Success field**, search for `crm_info.acquired`. The picker
   searches boolean fields only in sections Intake can read. Use a separate
   success field for each agent.
4. Choose **Timeout (seconds)** and **Retry limit**. The defaults are
   120 seconds per attempt and one additional attempt. Set the limit to
   zero to disable retries. Leave **Retry automatically after a timeout**
   selected for a lookup that can safely run again. Clear it if the agent
   should decide, ask permission again or stop.
5. Under **Require success before transfer**, select Billing from Intake's
   allowed destinations. Give only Billing the tools that require verification,
   such as an account balance lookup. Leave all destinations unchecked for
   a lookup that doesn't restrict transfers.
6. Review the section names and choose **Save tool**. The webhook receives
   the values in all sections Intake can read, along with call and flow
   identifiers, caller details and visible caller messages. If the caller
   spoke only to a different agent before reaching Intake, the message
   list can be empty. Ask for any answer the receiver needs at Intake.
7. [Configure the receiver](../integrations.md#register-the-receiver)
   with the endpoint ID and tenant public key. Each signed webhook includes
   a temporary token for sending the result. Agents using
   the same URL in this tenant share its registration. Each request carries
   its own section access.
8. Set the agent prompt, give the flow a name, save it and publish it.
   Requests require a named publication. Review the shared sections when you change
   the URL, variable definitions or read permissions.

The prompt tells the agent when to start a lookup and what to do next.
For example, you could give Intake these instructions.

> Once the caller provides their account reference, request verification
> with data_request. Transfer to Billing only after a successful verification.
> If Vxpipe schedules a retry, tell the caller “I haven't heard back yet,
> so I'll try once more.” On a rejection, delivery failure or final timeout,
> offer general support without discussing account details. Keep customer
> identifiers private.

For an LLM agent, keep questions to the caller separate from the lookup.
If the model tries to speak and start a data request in the same response,
Vxpipe withholds both and asks for a reply without tools. The caller can
then answer. A silent lookup can still run whenever that agent has the
tool. If you require explicit consent, keep the tool off the general desk
and route only callers who opt in to an agent with lookup access. Give
that agent its own instructions for checking consent before the lookup.

## What the caller hears

On a new attempt the agent says a short sentence such as “Let me check that
for you.” After the announcement, the caller hears the [Transfer to agent
wait sound](opening-audio.md#wait-sounds). Choose **Silence** in that slot
for a quiet wait. Speaking during the wait neither interrupts it nor supplies
another answer. The wait ends on a result, delivery failure or timeout, and
also stops on transfer or hangup. A result during the announcement can skip
the music. An announced transfer or hangup cannot queue a second line
over the lookup announcement or music.

The timeout starts when Vxpipe accepts each request. It includes the first
wait announcement and any network redelivery. Redelivery uses the original
request ID and does not repeat the announcement or spend a retry. Each
fresh attempt gets a new ID and a full window for the receiver to answer.

For an LLM agent, the announcement after acceptance has no tools. The
agent gets its tools back on a result, a delivery failure or a timeout
without an automatic retry.
Duplicate acknowledgments stay in the conversation history without
starting a new reply.

### Choose who retries

**Automatic** is selected when you add a new data request in the editor.
For example, with a retry limit of one, the caller can hear the following
sequence.

1. The agent starts the lookup, says “Let me check that for you” and waits.
2. If the first request times out, the wait sound stops. The agent has one
   turn to explain the retry. No tools can run in that turn.
3. Vxpipe waits for the announcement to finish playing and for one quiet
   second. If the caller speaks during either, Vxpipe cancels the retry.
   Otherwise it sends the second request and resumes the wait sound.
4. The agent receives the result or a final timeout and follows your
   instructions. There is no third attempt.

Vxpipe retries only an unanswered request for the same caller and active
agent. A rejection, a delivery failure, a transfer or a change to the
evidence can end the sequence. A missing or incomplete announcement
cannot start another request. Give the agent a fallback for those cases.
Use automatic mode for repeatable lookups. A receiver could still be
working on the expired request when the new one arrives.

**Agent decides** applies when the checkbox is clear. The agent receives
the timeout and may request another attempt if eligible. Use this mode to
ask the caller before each retry. A fresh request in this mode gets its
announcement after acceptance. In either mode, the retry limit counts
additional attempts for that agent across the call. A limit of two
allows up to three requests. No polling is needed.

Existing tools retain their behavior when you edit them. In a flow
definition, set `settings.retry_mode` to `"automatic"` to opt in. Setting
it to `"agent"` or omitting it leaves the decision to the agent. Remove
instructions that ask the agent to call `idle` or to start another lookup
itself when switching to automatic retries.

## Use the decision

Only the configured boolean decides the result. A true value grants this
agent's approval for the current caller. A false value records a rejection.
An unset value means there is no current decision. A timeout or delivery
failure leaves it unset. An early rejection or delivery failure cannot open a
new attempt before the original deadline. A delayed response after a delivery
failure may still arrive before that deadline.

Replacing the caller or disabling the webhook invalidates a previous
decision. A retry clears an earlier rejection. Transferring away and back
preserves the agent's attempt count and deadline.

## Require success before transfer

A successful request does not start a transfer. The agent still has to
request one. When the call reaches a transfer, Vxpipe checks the normal
transfer permissions and the requirements for that route.

Selecting Billing on Intake restricts **only transfers from Intake to Billing**.
General Support can still transfer directly to Billing if its own transfer
settings allow it. If General Support also requires verification, it must
get its own successful result. Intake's result cannot unlock that route.

The editor lists destinations by participant name. Removing Billing from
Intake's transfer destinations also clears its success requirement on Intake.
If you add Billing back later, select it again to require verification.

If Billing should only receive verified callers, route callers through Intake
and remove any direct routes that would skip verification.

A blocked transfer does not start a data request. Tell the agent when to run
the lookup and what to do if it fails.

## Webhook updates

The [response endpoint](../platform-api.md#respond-to-a-data-request)
updates the active call. The webhook can update declared fields in sections
the requesting agent can read, even if the agent has no write access. It cannot
change another agent's success field. An agent that takes over later can read only
sections allowed by its own permissions.
