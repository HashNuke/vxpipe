---
title: Recording
description: Record call audio as a multitrack file and control when each participant is recorded.
sidebar:
  order: 7
---

Recording is off by default. When a flow turns it on, Vxpipe records each
participant connection on its own track and stores the result in the
installation's object storage. Transcript storage is a separate setting.

## Before you start

Recordings need S3-compatible object storage and a database. Set
`STORAGE_BUCKET` and the related `AWS_*` variables in the
[deployment settings](../operations.md#deployment-settings).

Without storage, a flow can still turn recording on. Saving and publishing it
shows a `recording_unavailable` warning, which does not block publication.
Calls proceed without being recorded, and Call details shows **Recording
unavailable**.

## Turn recording on

Open **Call settings → Media** and set **Record audio** to **On**. In flow JSON,
this is `"media_policy": {"record_audio": true}`. Omitting the field, or choosing
**Off**, records nothing.

**Save transcripts**, in the same panel, controls transcript storage
independently. Turning recording off does not stop transcripts from being saved,
and the reverse.

### Pause recording during Entry

With recording on, **Record during Entry** appears below **Record audio** and is
checked by default. Clear it to silence every track, the caller's included, from
pick-up until Entry hands off or the call ends. This keeps a
[keypad menu](keypad-menus.md) or opening out of the recording. In JSON, it sets
`participants.__entry__.while_present.record_audio` to `false`. Turning **Record
audio** off hides the checkbox and keeps your choice for the next time recording
is enabled.

### Stop recording while a participant is present

Open a participant's **Media** tab and set **Record audio** to **Don't record**.
Every track is silenced for as long as that participant is in the call, for
example while a staff member who should not be recorded is connected.
**Inherit**, the default, follows the call-wide setting. In JSON, set
`participants.<key>.while_present.record_audio` to `false`.

A denial always wins. No other setting can override a call-wide **Off** or a
participant's **Don't record**, and recording does not give anyone access to
another participant's private media.

## Download a recording

Open [Call details](../call-details.md#recording-and-published-details) to play
the recorded tracks together or download them separately in one file. The
player keeps silent intervals between recorded segments. For example, when
the first and last minutes of a three-minute call are recorded, the last
minute starts at 2:00. The timeline spans the earliest recording start to
the latest recording end, so it can be shorter than the call.


| Label | Meaning |
| --- | --- |
| **Download recording** | The call was recorded. Select it to download the file. |
| **Recording unavailable** | The flow asked for a recording, but none could be stored. For example, the installation had no recording storage. |
| **Not recorded** | The flow did not ask for a recording. |

Whether a call was recorded is decided when it starts. Adding or removing
storage later does not change how earlier calls are reported.

The download is a single Matroska file (`call-<id>.mka`). Tracks are named by
participant key. The first connection is `caller`; later reconnections append a
count (`caller-1`, `caller-2`). A `__room__` track carries audio the room itself
played, such as the opening and wait sounds. Every track starts at the same
room-clock zero, with silence covering gaps and the time before a track starts.
The [opening](opening-audio.md) is captured on the room track, never on the
caller's track.

Playback and download require a Console session with read access to the call.
API keys cannot access recordings. See the
[call artifact routes](../platform-api.md#browser-session-operations).
