import { expect, test } from "vitest";
import fixture from "../../../../../vxpipe_call_engine/test/fixtures/typed_prompt_bindings.json";
import { parseSource } from "./source";
import { validateSource } from "./validation";

test.each(fixture.cases)("editable source accepts the portable binding contract for $name", (example) => {
  const { name, valid, ...binding } = example;
  const prefix = "📋 Check the caller’s request carefully before acting.\r\n";
  const prompt = prefix + binding.text + " and confirm the result with the caller before ending the conversation.";
  const start = new TextEncoder().encode(prefix).length;
  const end = start + new TextEncoder().encode(binding.text).length;
  const owner = { ...fixture.source.participants.owner, prompt, prompt_mentions: [{ ...binding, start, end }] };
  const input = { ...fixture.source, participants: { ...fixture.source.participants, owner } };
  const issues = validateSource(parseSource(JSON.stringify(input)).flowDefinition);
  expect(issues.filter((issue) => issue.path.includes("prompt_mentions")).length === 0, name).toBe(valid);
});
