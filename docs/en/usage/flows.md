---
title: Flows and variables
description: Author and publish incoming or outgoing conversations without exposing credentials.
sidebar:
  order: 7
---

Open a tenant's **Flows** and click **New flow** to open an unsaved incoming-call
draft in the editor. The caller starts on the web connection. You can also open an
existing flow from the list. Call direction is fixed after the first save.

In the editor, give each agent a prompt of at least 100 characters, select its
capabilities and define the transfers it may request. New agents start with the
Hangup tool enabled; you can edit or remove it in Tools.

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
Publication requires that conflict to be resolved. Other validation errors,
including unsupported model/tool combinations, still block saving. A failed save creates no
revision and keeps your unsaved edits in the editor. Errors point to the relevant
participant or setting.

The editor's ellipsis menu opens the JSON source. Current new source uses
`schema_version: "20261128.01"`. Use the
[development example](../../../examples/flows/development.json) as a complete
text-call starting point; supply the selected provider credential before saving.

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
seconds and accepts 5–60 seconds. See [Telephony](telephony.md).

For a staff phone transfer, open the participant’s **Connection** tab. **Call to**
sets the destination. **Call from** sets the caller ID for that staff leg. Choose
**Same as incoming number** for a fixed incoming phone number on the same
service, or **Another number** from that service’s voice inventory. A number
already assigned to an inbound route can also be a caller ID. Each staff
participant can have its own number.

In flow JSON, set `connection.caller_id` to `{"type":"incoming_number"}` or
`{"type":"number","number":"+15550001201"}` on the staff dial connection.
Saving, publishing and preparing a call each check the carrier inventory. If a
number becomes available after saving, retry Publish on the same revision.

## Models and speech

Open **Call settings → Models** to configure the defaults for this flow.

| Control | What it selects |
| --- | --- |
| AI agent type | The response path for agents that inherit the call type. |
| Text-to-Speech (TTS) | The voice that speaks an LLM agent’s reply. |
| LLM | The model that generates the text of an LLM agent’s reply. |
| Speech-to-Speech (STS) | The native speech model for an agent on the STS path. |
| Speech-to-Text (STT) | The recognizer for human speech. |
| Decisions | The model that evaluates enabled guardrail questions. |

Every flow sets `defaults.model_type` to `llm` or `speech_to_speech`. On an
agent’s **Models** tab, **Inherit from call settings** follows that choice.
You can also select a type just for that agent. Within the selected path, an
agent uses each call selection unless it has its own override. An override
replaces the full selection, including its provider, model, credential and voice.

Switching either type, including switching back to **Inherit**, preserves the
saved models for both paths. For example, an agent can keep a named STS voice
while using the call’s LLM and TTS. Switching the agent back to STS restores
that voice.

A draft can be saved with a missing response model or Decisions model. Review
the affected agents and fields before publishing. Both LLM and TTS are required
on the text path. STS is required on the native path. When a selected TTS model
requires a voice, choose one before saving, even if its path is inactive.
Use `credential_name` to refer to a saved provider connection.

Use the agent participant's `first_message.mode` to choose who speaks first.

| Console option | API value | Behavior |
| --- | --- | --- |
| Wait for input | `wait_for_input` | The agent waits for the caller to speak. |
| Agent speaks first | `agent_speaks_first` | The model creates a brief greeting based on the agent prompt. |
| Fixed text | `fixed_text` | The agent says the exact greeting in `first_message.text`. |

The initial incoming agent defaults to **Wait for input**. The initial outgoing
agent defaults to **Agent speaks first**. Saved flows using the earlier
`generated` and `fixed` values still work.

### Participant names and prompt mentions

In flow JSON, participant keys that start and end with `__` are reserved for internal use. You can use `room` as a participant key.

Give each participant a unique name in the flow editor. Select that name on the canvas, in **Handled by**, or in the transfer tool’s allowed destinations. New participants receive a short reference such as `p5`. Renaming a participant updates its label throughout the editor and preserves its connections. Existing participants use their original reference as their name until you give them one.

Agent prompts accept Markdown. Type `@` in prose to open the mention list. It includes the agent’s allowed transfer destinations and its enabled tools. Keep typing in the prompt to filter, then select a result to bind it. Escape leaves what you typed as ordinary text. Email addresses and unselected or pasted tool and participant names stay literal.

Participants appear with an agent or person icon and their current name. Tools appear with a wrench. For an MCP tool, the displayed name joins the connection name shown in the participant’s **Tools** settings and the actual tool name with a dot. For example, `@tododist-mcp-server`, `@create_tasks` and `@tododist-mcp-server.create_tasks` can all find **tododist-mcp-server.create_tasks**. Selecting it shows that dotted name in the prompt, including after reopening. The model receives the registered tool name.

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


### Participant guardrails

To connect TypeSafe, open **Integrations → AI models → TypeSafe**, enter the API key from the TypeSafe console and choose **Save**. Existing OpenAI and Google AI Studio connections also support Decisions. [TypeSafe console](https://console.typesafe.ai/)

In **Call settings → Models**, choose the Decisions provider and model. A flow with guardrail questions requires a Decisions model before publication. The editor uses the configured connection. TypeSafe provides the Jev models and uses the provider ID `jev` in the flow. Open an agent’s **Guardrails** tab to add questions. Each agent has its own lists and shares the call’s Decisions selection. An empty list makes zero provider requests for that event.

| Event | When the questions run |
| --- | --- |
| Before turn | When an LLM + TTS agent receives final speech or typed input. |
| After turn | Before the agent releases a reply that contains speech, including speech proposed alongside tools. A tool-only reply skips this event. |
| Before outgoing transfer | When the sending agent requests a transfer to an allowed destination. This also applies to native speech agents. Configure allowed destinations on the agent’s transfer tool. |

Before checking speech or a transfer in a model response, Guardrails validates every proposed tool’s arguments against the tools available to the agent. A transfer must name an allowed destination. A human destination requires a nonblank reason of at most 1,024 characters. Omit the reason for an agent destination. An invalid proposal ends the turn with `invalid_response` before Decisions, tool execution or playback.

When a sending agent has **Before outgoing transfer** questions, each model response may propose one transfer. If it proposes two or more, even to the same destination, the turn fails with `invalid_response` before Decisions checks the proposal. The caller hears no speech from that response and none of its tools start. A later response can request a single transfer.

For each question choose **Required answer**, set **Probability threshold** and optionally write a **Response**. The score always measures the probability of Yes. With the default threshold of 0.70, required **Yes** passes at 0.70 or above. Required **No** passes below 0.70. For example, “Is the caller requesting someone else’s account details?” with required No will block at exactly 0.70.

The flow JSON stores each question inside the participant. A new question can be written as follows.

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

When a check blocks, each failed question contributes one private line to the conversational model, in the order shown in the editor. Your response is passed verbatim. A blank response produces a line such as `Failed guardrail: Is the caller requesting someone else's account details? Required: No.` The response guides the model when it composes its reply. Rejected input, drafts and temporary feedback stay out of its subsequent conversation history. A checker error ends the affected response without releasing speech or tools.

When speech, an ordinary tool and a transfer are proposed together, the speech and transfer checks run together. Both must pass before any part of the proposal runs. Transfer and hangup wait for earlier ordinary tool work in the batch to finish, including non-blocking tools.

### Conversation languages

In **Call settings → Models**, choose conversation languages in priority order. The flow stores the complete selection at the top level.

```json
"conversation_languages": ["en-GB", "en-US", "es-MX"]
```

Each speech model uses the hints it supports. For example, Scribe receives English as its primary language and Spanish once as a secondary language. A model that accepts a single hint skips unsupported selections and uses the first one it recognizes. Models that support regional tags can receive both English variants. Flux English uses no hints. Flux Multi keeps its multilingual model identity even with just one English hint.

Choose **Automatic** to clear the list and use each provider’s default behavior. Models without language hints and models that recognize none of the selected languages receive no hint. Existing flows without this field retain their per-model language settings, including Scribe’s legacy `options.language_code`. Setting the call-wide field explicitly overrides those settings, including when the list is empty.

## Variables

Call variables are named sections, each with an object schema. Agents receive
explicit read/write permissions for sections. A section cannot itself have an
`enum`; individual fields, nested fields and array items can.

In **Call settings → Variables**, choose **Add section**, then **Add variable**
inside that section. To grant access, select an agent participant and open its
**Data** tab. Under **Section permissions**, choose **No access**, **Read**, or
**Read and write** for each section. The permission applies to every variable in
that section.

The **Enum?** option is unavailable for `boolean` and `object` variables. A
boolean already has two values, and an object defines its values through its
fields. Switching a variable to one of these types clears its enum values.

Variable values accept `null` by default. Set `nullable: false` to require a
non-null value at a particular schema node:

```json
{
  "type": "object",
  "properties": {
    "name": {"type":"string","nullable":false},
    "party_size": {"type":"integer","enum":[1,2,3,4]}
  },
  "required": ["name"],
  "additionalProperties": false
}
```

Here `party_size` permits the listed integers or `null`; it does not accept `"2"`.
Requiredness and nullability are separate. Missing sections/fields are not filled
automatically, and updates do not coerce values. Existing schema constraints
survive unrelated editor changes.

## Keypad actions

Keypad actions let a phone caller, or a staff member on a phone, press a key to
transfer the call or set a boolean variable. They apply to Telnyx and Twilio
phone calls only; browser callers have no keypad. See
[Keypad presses during a call](telephony.md#keypad-presses-during-a-call) for
runtime behavior.

Select a participant and open its **Data** tab. For an agent, the **Keypad**
section appears below **Section permissions**. Choose **Add**, then pick:

- **Key:** `0`–`9`, `*` or `#`. Keys already used for the same presser are
  disabled.
- **Action:** **Variable** sets a boolean variable to `true`. **Transfer** moves
  the caller to another participant.
- **Variable** or **Destination:** the target of the action. Both lists are
  searchable.

The variable list offers only boolean variables, including nested boolean fields
of object variables, in sections this agent can **Read and write**. A variable
typed `boolean` or `["boolean", "null"]` counts as boolean. Fields inside arrays
are not offered. The destination list offers only participants in the agent's
**Transfers** list. When a list is empty, the modal explains what to change.

An AI agent's keypad actions are always pressed by the caller, while that agent
is handling the call. A human staff participant also has a **Data** tab with a
Keypad section. Its modal adds **Pressed by**:

| Pressed by | Who presses the key |
| --- | --- |
| **Caller** | The caller, while this staff member is handling the call. |
| **Agent** | The staff member, on their own phone, after accepting the transfer. |

Staff keypad actions can only transfer, and only to an agent. Staff members have
no Transfers list; the keypad action itself allows that transfer. For example,
Agent key `9` → **Reception** lets the staff member send the caller back to the
Reception agent. Each key can be used once per presser, so a staff participant
can have both Caller `9` and Agent `9`.

Rows are sorted by key (1–9, 0, `*`, `#`), with Caller before Agent for the same
key. Each row shows **Key 6**, for example, with a **Caller** or
**Agent** badge, an icon for the action and its target. Renaming a participant
updates transfer targets that reference it. If a target becomes invalid, for example the
destination was removed from Transfers, write access was revoked, or the variable
was deleted or is no longer boolean, the row stays and shows the issue. Edit or
delete it before saving. Read-only documents show the rows without Add, Edit or
Delete.

In JSON, `keypad_actions` groups actions by presser, then by key. This agent transfers
to `billing` on key 6 and sets `service_request.callback_requested` on key 1:

```json
{
  "keypad_actions": {
    "caller": {
      "6": {"type": "transfer", "participant": "billing"},
      "1": {"type": "variable", "section": "service_request", "path": ["callback_requested"]}
    }
  }
}
```

Use `caller` for a caller press. On human participants, use `self` for a staff press.
`participant` names a participant key, and `path` lists the property names
inside `section`. Unknown fields, keys and action types are rejected. An absent
or empty object means no keypad actions. A presser with an empty object has no actions.

The flow also accepts an optional top-level `"dtmf": {"source": "media_stream"}`.
It defaults to `media_stream`, which is currently the only value, and the editor
does not show it.

### Entry keypad menu

Select the **Entry** card to open **Call settings → Connection**. Under **Keypad**,
choose **Add**, select a key and a transfer destination, then **Save** the action.
Repeat for each destination. Callers must wait until the opening finishes to press a key.

With at least one action, set **Wait for a key (seconds)** to 1–30 (default 7).
Under **If no key is pressed**, choose **Hang up** (default) or **Hand off to**
the participant selected in **Handled by**. Browser callers have no keypad and
always get this outcome. Delete the last action to restore immediate handoff.

For example, this source sends callers who press 1 to Billing and callers who
wait to the default handler.

```json
{
  "participants": {
    "__entry__": {
      "type": "entry",
      "keypad_actions": {
        "caller": { "1": { "type": "transfer", "participant": "billing" } }
      },
      "wait_for_key_ms": 7000,
      "on_no_key": "handoff",
      "while_present": { "record_audio": false }
    }
  }
}
```

Add the named destination alongside Entry in `participants`. Each key transfers the
caller to an agent or a human configured with `admission: "transfer"`. The wait
starts when opening playback finishes. Without an opening, it starts once the
caller connects and startup resources are ready. An unmapped key leaves the
original deadline in place.

Each staff destination admitted by transfer needs a voice for its private briefing.
Set **Text-to-Speech** under **Call settings → Models**, or choose a voice on the
staff participant’s **Models** tab. Transfers from Entry and from an agent use the
destination’s voice. The caller-facing announcement uses the speaking agent’s voice.

The default wait is 7 seconds. Set `wait_for_key_ms` to 1000–30000 milliseconds
to change it. The default `on_no_key` is `"hangup"`, which ends the call with
**Call ended: no key pressed**. Use `"handoff"` to continue to `handled_by`.
With no Entry keypad actions, omit both settings for immediate handoff.

In this example, `while_present.record_audio: false` silences every recording
track, including the caller's, from pick-up until Entry hands off or the call
ends. Omit the field or use `"inherit"` to follow the call-wide recording setting.

## Openings, waits and media policy

On the **Entry** card, choose **None**, **Text**, or **Audio file URL**. A text
opening uses Entry’s voice override when present and otherwise uses **Call
settings → Models → Text-to-Speech**. You can play it before either an LLM or
a speech-to-speech receptionist. A file opening uses an HTTPS audio URL and
needs no voice. Keep credentials and signed URLs out of the flow.

In flow JSON, put the opening on `participants.__entry__.opening`, for example
`{"type":"text","text":"Welcome."}` or
`{"type":"file_url","url":"https://assets.example.org/welcome.wav"}`.
Omit `opening` or use `{"type":"none"}` for silence. Put a complete Entry voice
override at `participants.__entry__.capabilities.text_to_speech`.

The caller cannot interrupt the protected opening before actual playback completes;
opening output is private to the caller. When the call is recorded, the opening
is captured on the room track, never on the caller's track.

With no Entry keypad actions, Entry hands the caller to the configured agent
after the opening finishes, or as soon as the caller connects if there is no opening.
The caller hears the configured agent transfer wait sound while the agent starts.
On handoff to a human start-call receiver, Entry releases the caller directly.

In **Call settings → Media**, wait sounds cover setup, agent transfers, human transfers and joining. The editor
offers built-ins, an audio URL and silence. Previewing a sound does not modify the
call's runtime state.

Recording is opt-in and transcript persistence is separate. In
**Call settings → Media**, **Record audio** defaults to **Off**; turn it
**On** to record the call. **Record during Entry** appears directly below and is
checked by default. Clear it to silence every track from pick-up until Entry
hands off or the call ends. Turning **Record audio** off hides the checkbox and
keeps your choice for the next time recording is enabled.

A participant-level **Don't record** silences that
participant's present interval in every track, and a call-wide off records
nothing. An Allow choice elsewhere does not override a call-wide denial or grant
another participant access to private media. Tools have separate [visibility and
conversation behavior](agents-and-tools.md#conversation-behavior).

A recorded call downloads from its call-details page as one Matroska file
(`recording.mka`). Tracks are named by participant key — the first connection
is `caller`, later reconnections append a count (`caller-1`, `caller-2`) —
plus a `__room__` track carrying audio the room itself played, such as the opening
and wait sounds. Every track starts at the same room-clock zero, with silence
covering gaps and the time before a track starts.

Human STT starts on its first nonempty transcript by default, and the
recognizer decides when the caller's turn ends. JSON authors can set
`speech_to_text.vad: true` beside the provider/model fields to let local voice
activity detection decide both instead. The turn starts when local speech is
detected. It ends after about 0.8 seconds of local silence. If the caller speaks
again within that window, the same turn continues.

For Fish Audio connection, voice and language settings, see [Fish Audio speech](../fish-audio.md).

When the turn ends, Vxpipe asks the recognizer to finalize its text. ElevenLabs
Scribe, AssemblyAI Realtime Agent, Deepgram Flux, Gemini Transcribe Live and Fish Audio Transcribe Stream 1
support this. Cartesia Ink and Morse have no finalize command, so Vxpipe waits
a short, bounded time for their final text and otherwise ends the turn with the
latest text it received. Pauses shorter than the silence window stay in one
turn, even when the recognizer splits them into segments.

There is no Console VAD toggle, and the setting does not apply to native
speech-to-speech models.

### Cartesia recognition models

The Cartesia connection uses one API key for recognition and synthesis. Ink 2
(`ink-2`), the default recognizer, automatically detects English, French, Hindi,
Japanese and Spanish. Ink Preview (`ink-preview`) supports 44 languages and
accepts up to six hints. Set **Conversation languages** in priority order.
For Ink Preview, Vxpipe selects supported base codes, removes duplicates and
sends the first six. For example, `tl-PH`, `en-GB` and `en-US` send `tl` and
`en`. An empty selection or no supported matches uses automatic detection.
Cartesia may update its preview model. [Cartesia language reference](https://docs.cartesia.ai/use-the-api/stt/languages)

### Soniox regional speech models

Connect Soniox in Console with the project API key and region (United States, European Union, Japan or India). **Test credentials** lists STT models in the selected region. To change the region on an existing connection, select the new region and leave the masked key field empty to retain the stored key.

Choose `stt-rt-v6` for caller transcription. It uses ordered, distinct supported conversation languages as non-strict recognition hints and detects languages automatically when there are no hints. Soniox's endpoint marker closes a provider-owned turn. With local VAD enabled, Vxpipe owns the boundary and waits briefly for final text.

Choose `tts-rt-v2` for speech synthesis. Synthesis uses the first supported conversation language and defaults to English. Simplified Chinese, Latin-script Serbian and Bosnian, and Cyrillic Kazakh are supported for synthesis. The initial voice is Adrian. Browse shared voices from the selected connection and model by gender, age, accent, use case or style. Select **Use voice** to store its exact ID. Listen to samples under **Text-to-speech → Voices** in the [Soniox Console](https://console.soniox.com/).

### Model and voice catalogs

Search the **Model** field by name or provider model ID. The recommended model appears first when available. LLM choices refresh daily from models.dev. If a saved model disappears, the editor marks it **(saved)**. Choose an available model and publish the revised flow before starting another call.

For Rime, ElevenLabs, Inworld, Mistral, Soniox, and MiniMax, the voice picker can show saved catalog data while a background job checks the provider. When the cache is empty, the picker can show live results from the provider. **Refresh voices** requests another check. Account catalogs follow the selected credential, and reconnecting loads voices for its new version. Rime shares its public catalog across connections.

The voice field shows the selected voice's catalog name. After switching the text-to-speech provider or model, select **Choose a voice** to open its catalog. When a provider supports in-app audio previews, use the play button beside a voice to hear it. **Use voice** applies the selection. Models with a voice picker require an explicit voice before the flow can be saved or published.

Deepgram supplies public model-language metadata. To enable authenticated language discovery, configure a platform connection named `catalog` for ElevenLabs or Soniox. The editor uses the adapter's language list while provider metadata is unavailable.

### ElevenLabs Scribe models

An ElevenLabs connection supports both `scribe_v2_realtime` (Scribe v2 Realtime)
and `scribe_v3_live` (Scribe v3 Live). Select either model under Speech to text in
the editor, or set it inside a flow’s `capabilities`:

```json
{
  "speech_to_text": {
    "provider": "elevenlabs",
    "model": "scribe_v3_live"
  }
}
```

Use `credential_name` when selecting a named connection. Both models use the same
ElevenLabs API key. Existing flows keep their selected model; the default remains
Scribe v2 Realtime. Both use Vxpipe's existing transcript onset and inferred-gap
turn handling, described in [the speech runtime](../development/speech-runtime.md#input-and-caller-turns).

### Inworld service bindings

Connect Inworld in Console with an API key from Inworld Portal. Testing the credential checks access to the workspace voice catalog. Voice discovery and previews use the workspace associated with the selected service binding.

Select `inworld/inworld-stt-1` for recognition and `inworld-tts-2` for synthesis. Recognition sends the first supported base language as a hint. Cantonese uses `yue` and Mandarin uses `zh`. For English, Chinese, Cantonese, Japanese, Korean, Russian, and Hindi, the hint also constrains the output script. Synthesis preserves supported Tier 1 locales such as `es-MX` and `es-ES`. Both models use automatic detection when no preference matches.

Use **Choose a voice** to browse or preview workspace voices. Native language describes the voice. Select the synthesis language separately. The call saves the exact voice ID, such as `Ashley`, and keeps it if catalog access later changes.

### Sarvam speech

Connect **Sarvam** under **Integrations → AI models**. Enter the API key
from the Sarvam dashboard. Testing the connection
checks read access to the provider’s model catalog. Speech access depends on the account's endpoint
permissions. Select the saved connection for the capability.

Select **Saaras v4** for transcription and **Bulbul v4 Flash** for synthesis.
For agent reasoning, choose a separate model inference provider. In an older flow with Sarvam inference, change that selection and publish a new revision. Conversation languages are tried in order.
For example, Hindi (`hi`) selects `hi-IN`; an unsupported regional variant
such as `en-US` is skipped. Recognition falls back to automatic detection and
synthesis to English (India). The voice picker searches personas by name, ID
and use case. Preview plays a short synthesis using the selected connection.
The speaker ID stays the same when the conversation language changes.

### AssemblyAI speech

Connect AssemblyAI in **Integrations → AI models** with an API key and select
**United States** or **European Union**. Transcription and synthesis use that
region. Existing connections created without a region use the US. To change the
region, edit the connection and leave the masked key field empty to retain the
stored key. Select its binding separately for speech to text or text to speech.
Credential save checks the local key shape.
Account access is checked when the provider opens a session.

Choose `assemblyai-stt-3-7-realtime-agent` for caller or staff transcription.
Conversation languages steer recognition in preference order. Regional variants
that resolve to the same hint are sent once. Mandarin maps to `zh` and Cantonese
to `yue`. Empty preferences use automatic recognition.

Choose `assemblyai-tts-1` for participant or opening speech. Synthesis uses the
first supported conversation language. Without a matching preference it uses
the voice's recorded language. The voice picker includes the published defaults
for English, Spanish, German, Italian, Portuguese and French. Use **Enter voice
ID** for a library slug, UUID or account voice copied from the AssemblyAI
dashboard. Vxpipe stores the exact ID. The account must have access to the voice
when the call starts.

### MiniMax speech synthesis

In **Integrations → AI models → MiniMax**, select **International** or **Mainland China**
and enter the API key for that region. **Test credentials** checks access to the
selected region's account voice library. Existing connections without a saved region use
International. Synthesis also requires access to Speech 2.8 Turbo and
sufficient balance. Save the binding in the intended tenant or platform scope.
Select the MiniMax connection under **Text to speech** for an opening message or agent.

Select `speech-2.8-turbo` and choose a system, cloned, or generated voice. The
default is `English_expressive_narrator`. The picker searches account voice IDs
and display names. A saved ID can still appear after its voice has been deleted.
Choose a replacement if synthesis fails for that ID.

The first supported Conversation Languages preference sets the language boost.
For example, Canadian French selects French, Mandarin selects Chinese, and
Cantonese selects Chinese,Yue. Empty or unmatched preferences use automatic
detection. Changing the language leaves the selected model and voice in place.
Each utterance requests raw mono PCM at 24 kHz on a fresh streaming connection.

### MorseCode API speech

Connect **MorseCode API** under **Integrations → AI models** with a **Base URL**.
For the hosted service enter `https://morsecode.vxpipe.com/`. A self-hosted
server must first be trusted by the operator through `MORSE_CODE_API_BASE_URL`;
enter that same origin as the connection's Base URL. The connection test checks
reachability at the chosen origin with no API key. Existing compatibility-key
connections keep working without changes.

Select `morse_stt_v1` for recognition and `morse_v1` with the Morse voice for
synthesis. The service exchanges Morse tones, not human speech.
