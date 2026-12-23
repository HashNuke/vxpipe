---
title: Opening audio
description: Choose what callers hear when the call is picked up and while the call or a transfer is being prepared.
sidebar:
  order: 9
---

The opening is the first thing a caller hears. It plays before any agent or staff
member takes the call. Wait sounds fill the silence while the call or a transfer
is being prepared.

## Opening

On the **Entry** card, set **Opening** to **None**, **Text**, or **Audio file URL**.
A text opening uses Entry’s voice override when present and otherwise uses **Call
settings → Models → Text-to-Speech**. You can play it before either an LLM or
a speech-to-speech receptionist. A file opening uses an HTTPS audio URL and
needs no voice. Keep credentials and signed URLs out of the flow.

In flow JSON, put the opening on `participants.__entry__.opening`, for example
`{"type":"text","text":"Welcome."}` or
`{"type":"file_url","url":"https://assets.example.org/welcome.wav"}`.
Omit `opening` or use `{"type":"none"}` for silence. Put a complete Entry voice
override at `participants.__entry__.capabilities.text_to_speech`.

The caller cannot interrupt the protected opening before actual playback completes;
opening output is private to the caller. Keypad presses during the opening are
ignored. When the call is [recorded](recording.md), the opening is captured on
the room track, never on the caller's track.

## After the opening

With no Entry [keypad menu](keypad-menus.md), Entry hands the caller to the
configured agent after the opening finishes, or as soon as the caller connects if
there is no opening. The caller hears the agent transfer wait sound while the
agent starts. On handoff to a human start-call receiver, Entry releases the
caller directly. With a keypad menu, the wait for a key starts when the opening
finishes.

For a [dialed handler](index.md#ring-a-staff-phone-first), the opening finishes
before dialing begins. **Transfer to human** supplies the caller’s ringback.
Choose **Silence** or **Audio URL** there to change it. The answering staff
member joins without **Transfer joining** music or a private briefing.

An agent's own first words are set separately by its
[first message](index.md#who-speaks-first).

## Wait sounds

Open **Call settings → Media → Wait sounds** to choose what is played while the
call or a [transfer](transfers.md) is being prepared:

| Slot | Who hears it, and when | Default |
| --- | --- | --- |
| **Call setup** | The caller, while the call starts up. | Phone ring |
| **Transfer to agent** | The caller, while an agent starts after the opening or a transfer, and after the agent announces a [data request](in-call-data-requests.md#what-the-caller-hears). | Cafe bossa |
| **Transfer to human** | The caller, while a staff member is reached. | Phone ring |
| **Transfer joining** | The staff member, while they are connected to the caller. | Cafe bossa |

Each slot offers the built-in sound, **Silence** or **Audio URL**. Use the play
button to preview a sound; previewing does not modify the call's runtime state.
In flow JSON, `wait_sounds` maps `call_setup`, `transfer_to_agent`,
`transfer_to_human` and `transfer_joining` to an HTTP or HTTPS audio URL. Prefer HTTPS.
Use `null` for silence. Omit a slot to use its built-in sound.
