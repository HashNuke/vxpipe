---
title: Variables
description: Declare structured call state and control which agents can read or write it.
sidebar:
  order: 3
---

Call variables are named sections, each with an object schema. Agents receive
explicit read/write permissions for sections. A section cannot itself have an
`enum`; individual fields, nested fields and array items can.

## Declare variables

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

## How variables are used

- Agents read and write their permitted sections through the
  [variable tools](calling-tools.md#call-variables), and can reference a field in
  their prompt with `{{section.field}}` (see
  [prompt mentions](index.md#participant-names-and-prompt-mentions)).
- A receiving agent after a [transfer](transfers.md) starts a fresh conversation
  and reads the sections it has permission to access.
- A staff member's [private briefing](transfers.md#private-briefings) can render
  any declared variable.
- A [keypad action](keypad-menus.md) can set a boolean variable to `true`.
- A [data request](calling-tools.md#request-data-during-a-call) reserves a
  nullable boolean in a read-only section for the receiver's decision.
  Leave it out of initial variables. Participant tools, the keypad and
  ordinary API edits cannot set it.
- A [scoped API edit](../platform-api.md#edit-variables-during-a-call)
  updates selected fields during a call without prompting the agent.
- The call-creation request can supply initial `variables`; see the
  [Platform API](../platform-api.md#create-and-join-a-call).

The **Variables** tab in [Call details](../call-details.md#inspect-keypad-presses-transfers-and-variables)
shows the final values and what last changed each one.
