---
title: Flows
description: Author and publish incoming or outgoing conversations without exposing credentials.
sidebar:
  order: 1
  label: Overview
---

A flow defines one kind of call: who calls whom, which agents and staff take part,
the models they use, the tools and transfers they may request, and what is
recorded. Open a tenant's **Flows** and click **New flow** to open an unsaved
incoming-call draft in the editor. The caller starts on the web connection. If you have a phone service but no available language model, the draft starts with a staff phone. Choose the connection and enter a destination before publishing. You
can also open an existing flow from the list. Call direction is fixed after the
first save.

You can also use the `vxpipe-flow-editor` skill through [Platform MCP](../platform-mcp.md#use-a-coding-agent). Specify privacy, greetings, handoffs and timing in plain language. Review the saved draft and any validation errors before publishing.

In the editor, give each agent a prompt of at least 100 characters, select its
capabilities and define the transfers it may request. New agents start with the
Hangup tool enabled; you can edit or remove it in Tools.

The rest of this section covers each part of a flow:

| Page | What it configures |
| --- | --- |
| [Asterisk SIP accounts](asterisk.md) | Private PBX logins, incoming calls and transfers to extensions. |
| [Configuring telephony and models](telephony-and-models.md) | Phone numbers and carriers, and the LLM, speech and voice models agents use. |
| [Variables](variables.md) | Structured call state and which agents can read or write it. |
| [Calling tools](calling-tools.md) | Platform, variable and MCP tools available to agents. |
| [In-call data requests](in-call-data-requests.md) | Asking an external service for a decision, waiting and restricting transfers. |
| [Transfer to agents](transfers.md) | Handing the caller to another agent or a staff member. |
| [Keypad menus](keypad-menus.md) | Phone keypad presses that transfer or set variables. |
| [Recording](recording.md) | Whether call audio is recorded, and for whom. |
| [Guardrails](guardrails.md) | Questions checked before and after agent turns and transfers. |
| [Opening audio](opening-audio.md) | What the caller hears on pick-up and while waiting. |

## Identity and publication

Flow IDs are database integers encoded as decimal strings, such as `"123"`.
They are allocated by the server and are not editable slugs or UUIDs. Flow names are
display labels and need not be unique. Every lookup remains tenant-scoped.

Saving updates the working draft without changing the published version number.
**Publish** creates the next version for changed content and updates its incoming
routes. Publishing unchanged content keeps the live version and routes. A
prepared/running call remains pinned to its original immutable source revision.
Saving or publishing never dials a phone number.

The editor and list show **v6 Published** or **v6 · Unpublished changes**, and
**Draft** before the first publication. Unsaved browser edits are marked separately.
Click the editor badge to see the latest three published versions and dates, with
**Live** marking the current one. Saved unpublished changes appear above them with
the last-save date. This is a reference list, not a version-switching control.
Existing installations may initially show only their known current publication.

In the editor, **Publish** saves valid unsaved edits first, then publishes that
saved revision. Use **Save as draft**
in the actions menu to save without publishing. A draft can retain a written opening while its default voice is being configured.
If publication fails after the save, the editor reports that it saved a draft
revision and keeps your unsaved edits in the editor. Errors point to the relevant
participant or setting.

The editor's ellipsis menu opens the JSON source. Current new source uses
`schema_version: "20261128.01"`. Use the
[development example](../../../../examples/flows/development.json) as a complete
text-call starting point; supply the selected provider credential before saving.
The [Platform API](../platform-api.md#tenants-flows-and-provider-catalogs) and
[Platform MCP](../platform-mcp.md) save and publish the same source.

## Direction and entry participant

Select the Entry card to open **Call settings → Connection**. Set the handler,
connection and opening here. For outgoing calls, this tab also sets the ring
timeout. The caller or callee remains a human participant in the source.
Choose its recognizer in **Call settings → Models → Speech-to-Text**.
Every flow with an LLM agent or an agent using external or hybrid speech turn
control needs this model before publication. Provider-controlled speech agents
can use native caller transcripts when the call has no recognizer. A staff
participant can inherit the call recognizer or select one in its **Models** tab.

Only the initial handler can use external or hybrid turn control as a transfer
destination. For an alternate speech-to-speech destination, choose provider
turn control. Draft issues identify each transfer or keypad action to correct.

**Save transcripts** controls storage. Live transcript routes determine which
participants can receive recognized speech, including when saving is off.

Exactly one of these direction blocks is present:

```json
{"incoming_call":{"caller":"customer","handled_by":"receptionist"}}
```

```json
{"outgoing_call":{"callee":"customer","handled_by":"receptionist","ring_timeout_ms":30000}}
```

An incoming caller is human with a receive/start-call connection. Its handler may
be an agent or human. Web connections admit a browser; phone connections name a
saved telephony service and an E.164 number.

An outgoing callee is human with a phone dial connection; its handler is an agent.
The destination is a fixed E.164 `number`, or the call-creation request's `to` when
the flow omits a number. The initial destination cannot come from a call variable.
The initial outgoing leg uses the saved service’s outbound caller ID. Ring timeout defaults to 30
seconds and accepts 5–60 seconds. See [Configuring telephony and models](telephony-and-models.md).

### Ring a staff phone first

To send callers straight to the library desk, set up a human participant with a
[fixed phone number](telephony-and-models.md) or [private extension](asterisk.md).
Set **Ring for** to 20 seconds on the librarian’s **Connection** tab. In Entry,
choose **Librarian** under **Handled by**. Under **If unanswered**, choose
**End call**, an agent or another staff member with a fixed number or private
extension. Variable destinations are available only for ordinary transfers.

This example rings the librarian first, then the backup desk if the librarian
is busy or does not answer. Each phone uses its own ring time. If the second
attempt fails, the call ends. If Vxpipe cannot confirm the first attempt has
stopped, it ends the call without starting another dial.

```json
{"incoming_call":{"caller":"customer","handled_by":"librarian","phone_handler":{"fallback":"backup_desk"}}}
```

For **End call**, use `"phone_handler": {}`. The explicit setting is required
for a dialed handler. Omit it for an agent or direct receiver.

By default the caller hears ringing while the phone dials. Use
[Transfer to human](opening-audio.md#wait-sounds) for silence or custom audio.
Once the phone answers and
audio is ready, both people can speak. **Voicemail can answer too.** If the
person must confirm before joining, use a [screened transfer](transfers.md).

## Who speaks first

Use the agent participant's `first_message.mode` to choose who speaks first.

| Console option | API value | Behavior |
| --- | --- | --- |
| Wait for input | `wait_for_input` | The agent waits for the caller to speak. |
| Agent speaks first | `agent_speaks_first` | The model creates a brief greeting based on the agent prompt. |
| Fixed text | `fixed_text` | The agent says the exact greeting in `first_message.text`. |

The initial incoming agent defaults to **Wait for input**. The initial outgoing
agent defaults to **Agent speaks first**. Saved flows using the earlier
`generated` and `fixed` values still work. To play something before any agent
starts, use the Entry [opening](opening-audio.md).

## Participant names and prompt mentions

In flow JSON, participant keys that start and end with `__` are reserved for internal use. You can use `room` as a participant key.

Use **Agent name** for AI and human agents. In **Call settings → Connection**, use **Caller name** for incoming calls and **Callee name** for outgoing calls. Each name must be unique within the flow. Select that name on the canvas, in **Handled by**, or in the transfer tool’s allowed destinations. New participants receive a short reference such as `p5`. Renaming a participant updates its label throughout the editor and preserves its connections. Existing participants use their original reference as their name until you give them one.

Agent prompts accept Markdown. Type `@` in prose to open the mention list. It includes the agent’s allowed transfer destinations and its enabled tools. Keep typing in the prompt to filter, then select a result to bind it. Escape leaves what you typed as ordinary text. Email addresses and unselected or pasted tool and participant names stay literal.

Agents appear with a bot or person icon and their current name. Tools appear with a wrench. For an MCP tool, the displayed name joins the connection name shown in the agent’s **Tools** settings and the actual tool name with a dot. For example, `@tododist-mcp-server`, `@create_tasks` and `@tododist-mcp-server.create_tasks` can all find **tododist-mcp-server.create_tasks**. Selecting it shows that dotted name in the prompt, including after reopening. The model receives the registered tool name.

Type `{{` to find fields in sections this agent can read. A complete reference such as `{{case.status}}` binds automatically when typed or pasted in prose. Inline and fenced code can contain literal examples. When a target becomes unavailable, replace the highlighted occurrence or convert it to plain text.

For example, select **Transfer** and **Billing desk** while composing “Use Transfer to reach Billing desk.” The agent stores the following prompt and bindings when the destination’s key is `p5`:

```json
{
  "prompt": "Use @tool:transfer to reach @participant:p5.",
  "transfers": ["p5"],
  "prompt_mentions": [
    {"start": 4, "end": 18, "text": "@tool:transfer", "kind": "tool", "tool_ref": "transfer", "target": {"type": "participant_transfer"}},
    {"start": 28, "end": 43, "text": "@participant:p5", "kind": "participant", "syntax": "qualified", "participant_ref": "p5"}
  ]
}
```

The model receives “Use transfer to reach p5.” Copying a selected participant or tool copies its authored Markdown token. Pasting that token leaves it literal until you select a binding. Previously saved participant mentions such as `@Billing desk` keep their original spelling and binding.

Source ranges count UTF-8 bytes from the start of the prompt. The end offset is exclusive. When sending source through HTTP or MCP, include a binding for each occurrence that should compile. For example, a prompt beginning with `{{case.status}}` uses `{"kind":"variable","section":"case","field":"status","text":"{{case.status}}","start":0,"end":15}`. The model sees `case.status` and can use `read_variables` to read its value. Use bracket notation for fields such as `{{case["claim number"]}}`.

The editor accepts flow source using `20261128.01`. Opening a saved revision preserves its authored names, references and source. If a tab opened before the editor update encounters a save conflict, copy any unsaved instructions, refresh the browser page, reopen the latest revision and reapply your edit. Select any participant or tool you want to bind.
