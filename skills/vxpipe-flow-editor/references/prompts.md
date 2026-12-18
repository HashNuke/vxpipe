# Voice prompts and bindings

Write instructions for a conversation the caller can hear. Use at least 100 trimmed characters for editor compatibility and at most 32,768 UTF-8 bytes. Put role and scope first. Separate successful actions, missing data, interruptions, failed tools, handoffs and closing. Keep each spoken turn short. Ask one question and wait. Read dates naturally and confirm ambiguous names. Do not speak markup, IDs or tool mechanics. On interruption, answer the new request before resuming. Never report success before the action completes.

Example for a scheduling assistant with an enabled availability lookup and a staff transfer:

> Help callers find an appointment time. Ask for the day, then wait. Check availability before offering at most two choices. Say times in the caller's timezone after confirming it. If no slots are available, ask for another day. If the check fails, offer a coordinator. Never claim a booking. On a request for a person, transfer with a brief reason and no personal details. If they decline further help, say goodbye and end the call.

An enabled tool or destination is required for every action. Use actual bindings below when referring to names. The system already supplies action schemas and permitted variable access. Avoid duplicating schemas or placing dynamic records in the prompt. Set the first message separately. For native audio, allow natural pauses and avoid asking the model to emit text tags. Test the actual spoken output.

## What gets compiled

Markdown prose supports explicit typed mentions. Pasted labels and email addresses remain literal. Treat inline and fenced code as literal examples. Agent prompts do not perform Liquid interpolation. A bound `{{case.status}}` becomes the reference `case.status`. Instruct the agent to read the value with read_variables before using it. For spaces use `{{case["claim number"]}}`. The participant must have read access. Human transfer notices have a different [Liquid contract](settings.md).

Every selected occurrence needs an entry in `prompt_mentions`. Start is a zero-based UTF-8 byte offset. End is exclusive. Ranges must be sorted, disjoint and match the exact token. Do not count code points, UTF-16 units or bytes in JSON-escaped text. Preserve existing legacy participant labels with their original binding when editing unrelated prose.

Use `python3 scripts/bind_prompt.py` from the installed skill directory. Pipe a JSON array of literal strings and explicitly chosen mention objects to stdin. It writes the prompt and mentions for that agent. For example, with p5 in transfers and read access to case:

```json
[
  "You answer billing questions. Read the current value of ",
  {"kind":"variable","section":"case","field":"status","text":"{{case.status}}"},
  " before describing a case. If the caller asks for a person, use ",
  {"kind":"tool","text":"@tool:transfer","tool_ref":"transfer","target":{"type":"participant_transfer"}},
  " to reach ",
  {"kind":"participant","syntax":"qualified","text":"@participant:p5","participant_ref":"p5"},
  ". Give only the issue category as the reason. If unavailable, offer to continue helping."
]
```

Include literal spacing and punctuation. Pass ordinary text as strings even if it looks like a token. Rebuild ranges whenever prose changes. For an edit, split the original UTF-8 bytes at saved ranges and preserve unchanged mention objects. The helper replaces offsets. It cannot verify permissions, Markdown context or resource availability. Validate on the server.

Tool text is `@tool:<local alias>` and tool_ref is the alias. Choose the exact target:

| Source | Target |
| --- | --- |
| Transfer | `{"type":"participant_transfer"}` |
| Variable access | `{"type":"call_variable","tool":"read_variables"}` |
| Built-in | `{"type":"platform","tool":"hangup"}` |
| Host | `{"type":"host","tool":"<host action>"}` |
| Saved MCP | `{"type":"mcp","integration":"<connection ID>","tool":"<remote name>"}` |

On rename, update the alias token, local tool map, overrides and all affected bindings together. A display-name change alone must preserve participant keys. If a target is removed, explicitly replace or remove related instructions and bindings.
