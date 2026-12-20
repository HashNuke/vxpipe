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
   zero to disable retries.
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
> If the request times out and a retry is available, try once more. On a
> rejection, delivery failure or final timeout, offer general support without
> discussing account details. Keep customer identifiers private.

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

The timeout starts when Vxpipe accepts the request and includes the
announcement and any network redelivery. After a timeout,
the agent uses its prompt to decide whether to retry. A fresh attempt gets
a new request ID, a new window, a retry announcement and another wait.
Network redelivery keeps the original ID and does not repeat the announcement.
The agent does not need to poll.

For an LLM agent, the announcement after acceptance has no tools. The
agent can use its tools again when it receives the result or timeout.
Duplicate acknowledgments stay in the conversation history without
starting a new reply.

### Explain a retry before sending it

The standard retry announcement follows acceptance of the new request.
To give callers a chance to stop a retry, enable the **Idle** tool for the
LLM agent and add instructions like these.

> On the first timeout, if a retry is available, say “I haven't heard back
> yet, so I'll try once more.” Use idle for one second with that message.
> If the caller responds, address their answer and cancel the planned
> retry. Only when that pause expires uninterrupted, invoke data_request
> silently. Once accepted, say “Checking again now.” Then wait for the
> result. On a final timeout, offer general support.

The pause starts after the message finishes playing. The agent decides
whether to request the retry on the next turn. Set the retry limit to one
for this example. The limit alone never schedules a second request.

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
