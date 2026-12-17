---
title: Calling tools
description: Give LLM and speech-to-speech agents the same controlled tool behavior.
sidebar:
  order: 4
---

LLM-backed and native speech-to-speech agents use the same Vxpipe tool execution
path. The model requests a selected tool; Vxpipe validates arguments and current
authority, performs the operation, and returns a bounded result. Provider adapters
translate the wire protocol. They do not own tool policy or MCP credentials.

## Tool sources

| Source | Purpose |
| --- | --- |
| Platform | Built-in actions such as current time, data requests and whole-call hangup. |
| Transfers | Move responsibility to an allowlisted participant through the shared handoff lifecycle. |
| Call variables | Read/update sections allowed by that agent's permissions. |
| MCP | Invoke a selected tool on a tenant connection or an inherited platform connection. |
| Host | Application-defined tools registered by an embedding host. |

Configure an agent's tools in its flow. A public alias is the name shown to
the model; the binding identifies the actual operation. For example, these
entries belong inside an agent's `tools` map:

```json
{
  "current_time": {"type":"platform","tool":"get_current_time"},
  "end_call": {"type":"platform","tool":"hangup"}
}
```

Transfer and variable tools are derived from their respective permissions. A
prompt cannot grant access to an unselected tool or destination.

## Platform tools

`get_current_time` keeps working for existing flows. New flows can use the
`get_datetime` alias for the same operation. Both return the current date and
time in the configured [tenant timezone](../roles-and-tenants.md#tenant-name-and-timezone).
Tenants default to UTC. Regional zones follow daylight saving time where applicable.

Agents with a dedicated TTS voice can give the caller a short announcement before
hangup or transfer. For example, an agent can invoke `end_call` with
`{"announcement":"Thanks for calling. Goodbye."}`. A transfer takes the same
optional argument alongside its destination and any required reason. Put the
sentence in the tool argument once. The call plays it in the current voice and
ignores caller interruptions until playback drains. Omitting the argument requests
immediate action. Native speech-to-speech agents use their existing tool schemas.

When the agent determines that the caller's purpose is outside its remit and
there is no applicable handoff, the shared instructions direct it to invoke the
configured hangup tool in that turn. The same instruction applies when the
caller confirms they are finished. Configure a platform hangup binding for
agents that should end calls themselves.

## Request data during a call

Use `data_request` when an agent needs an answer from another system before
continuing. For example, Intake can ask your CRM to verify the caller before
transferring them to Billing. Both LLM agents with a voice and speech-to-speech
agents can use this tool.

### Set up Intake

1. In [Variables](variables.md), create a section named `crm_info`. Add
   `acquired` as a nullable boolean and `customer_id` as a string. Leave
   `acquired` unset. Give Intake **Read** access in its **Data** tab.
   No participant can have write access to this section. Put answers the
   agent collects in a separate section.
2. Give Intake **Read** access to any other sections the receiver needs,
   such as `customer` for `customer.tier`. The receiver can update declared
   fields in every section Intake can read, even if Intake cannot write to
   it. Another agent's success field stays protected. Keep unrelated data
   in separate sections.
3. Select Intake. Open **Tools → Add tool**, search for `data_request` and
   choose the built-in tool. Type your HTTPS endpoint in **Webhook URL**.
   Under **Success field**, search for `crm_info.acquired`. The picker
   searches boolean fields only in sections Intake can read. Use a separate
   success field for each agent.
4. Choose **Timeout (seconds)** and **Retry limit**. The defaults are
   120 seconds per attempt and one additional attempt. Set the limit to
   zero to disable retries.
5. Under **Protected actions**, select the **Identity evidence** sections
   that identify the account. Under **Require success before transfer**,
   select Billing from Intake's allowed destinations. Use **Require
   success before use** to protect selected tools.
6. Review **Data shared with the webhook**. In addition to the listed
   sections, the receiver gets call and flow identifiers, caller details
   and visible caller messages. Select **Approve sharing this data** and
   **Save tool**.
7. For a new URL, [store both credentials](../integrations.md#register-the-receiver)
   in your receiver before choosing **Done**. Saving the tool sets up the
   credentials immediately. Other agents in this tenant using the exact same
   URL share those credentials. Each request carries its own section access.
8. Set the agent prompt, give the flow a name, save it and publish it.
   Requests require a named publication. Recheck sharing when you change
   the URL, variable definitions or read permissions.

The prompt tells the agent when to start a lookup and what to do next.
For example, you could give Intake these instructions.

> Once the caller provides their account reference, request verification
> with data_request. Transfer to Billing only after a successful verification.
> If the request times out and a retry is available, try once more. On a
> rejection, delivery failure or final timeout, offer general support without
> discussing account details. Keep customer identifiers private.

### What the caller hears

On a new attempt the agent says a short sentence such as “Let me check that
for you.” After the announcement, the caller hears the [Transfer to agent
wait sound](opening-audio.md#wait-sounds). Choose **Silence** in that slot
for a quiet wait. Speaking during the wait neither interrupts it nor supplies
another answer. The wait ends on a result, delivery failure or timeout, and
also stops on transfer or hangup. A result during the announcement can skip
the music.

The timeout starts when Vxpipe accepts the request and includes the
announcement and any network redelivery. After a timeout,
the agent uses its prompt to decide whether to retry. A fresh attempt gets
a new request ID, a new window, a retry announcement and another wait.
Network redelivery keeps the original ID and does not repeat the announcement.
The agent does not need to poll.

### Use the decision

Only the configured boolean decides the result. A true value grants this
agent's approval for the current caller. A false value records a rejection.
An unset value means there is no current decision. A timeout or delivery
failure leaves it unset. An early rejection or delivery failure cannot open a
new attempt before the original deadline. A delayed response after a delivery
failure may still arrive before that deadline.

Changing identity evidence, replacing the caller or disabling the destination
invalidates a previous approval. A retry clears an earlier rejection.
Transferring away and back preserves the agent's attempt count and deadline.

Protection applies across the flow. When multiple agents protect the same
action, **every** required approval must be current. The action must also
be allowed by the agent's normal permissions. Each argument of a protected
tool must match an unambiguous, non-null field in every required response
by name, value and type. The success field is excluded. For example, return
`customer_id` exactly once per response if the tool takes `customer_id`.

The [response endpoint](../platform-api.md#respond-to-a-data-request)
updates the active call. An agent that takes over later can read only the
sections allowed by its own permissions.

## Transfers

The transfer tool offers only the destinations in the agent's **Transfers** list.
See [Transfer to agents](transfers.md) for allowed destinations, private
briefings and recovery. On phone calls, an agent's [keypad actions](keypad-menus.md)
let the caller press a key to transfer or set a boolean variable without a tool call.

## Call variables

The shared agent instructions limit caller intake to named fields in writable
[Call Variables](variables.md) sections. Agents can answer service questions without a form.
For a configured form, the agent can see the writable schemas and current
values, ask for missing fields, and save answers through the variable tools.
Calling `read_variables` with no arguments reads the agent's permitted sections.
Passing `sections` limits the result to the requested sections.

To save one answer, call `update_variable` with the field's literal JSON value:

```json
{"section_name":"caller_requests","variable_name":"service_area","variable_value":"Florida"}
```

Use `update_variables` with `section_name` and a `data` object to merge several answers.
Each write applies to the current section, including corrections made later in the call.
On a validation error, the tool returns `error.details.expected_schema` for the
arguments the agent can submit. A rejected write leaves the stored answers intact.

## Shared instructions

At agent activation, Vxpipe loads the deployed shared instructions and combines
them with the agent prompt from the flow. This also applies to previously
published revisions. Keep business-specific facts, tone and workflows in the
agent prompt. The dialogue format and conversation-summary instructions remain
part of the saved protocol revision.

## Select MCP tools

Use a platform connection inherited by the tenant, or [connect the server](../integrations.md#connect-an-mcp) with the tenant’s own account.
Select the required tool from its cached catalog. The published/prepared plan
pins the tool's descriptor and connection identity, without storing credentials
in the flow or model input.

Different tenants can see different catalogs at the same endpoint. A directory
listing is a setup template, not an authorized account. New tools discovered by a
refresh do not automatically become available to published agents. A changed
catalog or connection generation can require fresh preparation.

Each agent activation owns its live MCP connections. Two calls using the same
saved connection get independent live sessions. Transferring away or ending the
call retires those sessions. Separate background refresh jobs may still contact
the server to maintain the saved connection’s catalog; they do not reuse a call's session.

## LLM replies

All LLM agents use the same dialogue contract, including demo and configured samples.
You do not need to choose an OpenAI model or a model with native JSON Schema to
save and publish an agent. The model must still resolve normally, its options
must be valid, and a usable configured credential is required. Saving or
publishing validates configuration without making a live model request.

Vxpipe separates speech from conversation control. A speaker reply contains text;
a listener reply may contain a brief cue or remain silent. Only validated speech
text reaches audio and the transcript. A new activation of an older publication or prepared call uses the current dialogue
contract. Starting a call leaves its stored publication and plan intact.

A configured model can still refuse, time out, truncate its output, or return an
invalid reply. These are request failures, not successful silence. Vxpipe may
make one bounded format-correction attempt before any tool has been submitted,
within the original request deadline and remaining measured output allowance.
It does not repeat tool effects to repair a reply or silently change providers.
Generic integration support does not guarantee every upstream response will be
valid; test the selected model with your actual agent instructions and tools.

## Conversation behavior

`conversation_mode` defaults to `blocking`. The selected tool must finish before
that conversation resumes; caller input held during the block is discarded,
rather than replayed as a later turn. Use `non_blocking` for work that should
continue while the agent converses, subject to the provider/session's supported
semantic operations.

For a structured LLM voice agent, a tool call can include a short spoken message.
For example, the agent can say “Let me check” while a lookup runs. The agent gets
the actual outcome when the lookup finishes. If earlier speech is still playing,
the agent can prepare its reply and wait to speak. A caller who interrupts can
correct the request before the prepared reply plays.

Tool visibility controls what arguments/results can enter permitted history and
inspection. It is separate from whether a tool is allowed to run. The Console's
default is hidden; exposing tool data requires an explicit visibility choice.
Model results, stored history and user-facing audio are not interchangeable.

The common runtime bounds concurrency, deadlines and result size. Unsupported
native provider operations fail explicitly; shared execution does not imply that
every upstream model supports every continuation mode. Verify the actual selected
model, especially for background completion after an interruption.

## Failure and external effects

Argument validation or lost authority can reject a request before submission.
Once submitted, a timeout or lost connection may leave the remote outcome unknown.
Vxpipe does not automatically repeat a possibly mutating MCP call in that state.
Check the external system before asking the agent to retry a booking or payment.

Cancellation and call teardown stop local work and result delivery. They cannot
undo an action already accepted by an external server. A late result from a
retired activation cannot gain authority in a replacement activation. Successful
transfer or hangup can retire the source before a final spoken response.

See [Agent runtime](../../development/agents-and-mcp.md) for ownership and completion
contracts, and [Call details](../call-details.md#common-failures) for catalog and authorization failures.
