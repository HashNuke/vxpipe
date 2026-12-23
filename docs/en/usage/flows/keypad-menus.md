---
title: Keypad menus
description: Let phone callers and staff press keys to transfer the call or set a variable.
sidebar:
  order: 6
---

Keypad actions let a phone caller, or a staff member on a phone, press a key to
transfer the call or set a boolean variable. They apply to Telnyx and Twilio
phone calls only; browser callers have no keypad.

## Entry keypad menu

Select the **Entry** card to open **Call settings → Connection**. Under **Keypad**,
choose **Add**, select a key and a transfer destination, then **Save** the action.
Repeat for each destination. Callers must wait until the opening finishes to press a key.

With at least one action, set **Wait for a key (seconds)** to 1–30 (default 7).
Under **If no key is pressed**, choose **Hang up** (default) or **Hand off to**
the participant selected in **Handled by**. Browser callers have no keypad and
always get this outcome. Delete the last action to restore immediate handoff.
For example, map 1 to an agent and keep the default **Hang up** outcome to screen
outgoing calls.

This source sends callers who press 1 to Billing and callers who wait to the
default handler.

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

In this example, `while_present.record_audio: false` stops recording during
Entry; see [Recording](recording.md#pause-recording-during-entry).

For example, a caller who waits through the menu can reach the librarian by
[automatic pickup](index.md#ring-a-staff-phone-first) when the no-key action is
`handoff`. If pressing 6 transfers to that same librarian, the transfer still
requires acceptance. A key press never uses Entry’s **If unanswered** route.

## Agent and staff keypad actions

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

## Keypad presses during a call

Vxpipe reads DTMF presses from the media stream; Telnyx's
`call.dtmf.received` webhook copy is ignored, so each press counts once.

After Entry hands off, a caller's press is matched against the agent or staff
member handling the call. After a transfer, the new participant's keypad actions
apply, not the previous one's. A press is ignored, and recorded in
[Call details](../call-details.md#inspect-keypad-presses-transfers-and-variables)
with the reason, when:

- the current participant has no action for that key and presser,
- Entry is playing the opening for the caller,
- nobody is handling the call yet, or
- a transfer is already in progress, including repeated presses while it is
  being prepared.

A variable action sets the boolean to `true` with the current participant's write
permission; setting a variable that is already `true` changes nothing. A transfer
action uses the same [transfer](transfers.md) flow as the agent's transfer tool:
wait sounds, the transfer attempt timeout and failure handling. The destination
is checked again when the key is pressed.

A staff member called on a phone presses `1` to accept the transfer; other keys
are ignored until then. After accepting, their presses, `1` included, run their
own **Agent** keypad actions. A staff keypad transfer moves the caller to the
chosen agent, which starts a fresh conversation, and the staff member leaves.
Staff who join from the browser have no keypad.
