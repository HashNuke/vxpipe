import { expect, test } from "vitest";
import { editorFixture } from "./editorFixtures";
import { canvasGraph, canConnectParticipants } from "./flow-layout";

test("canvas derives participant cards and locked entry edge without changing the source", () => {
  const before = JSON.stringify(editorFixture);
  const graph = canvasGraph(editorFixture, "intake", { intake: 2 });
  expect(graph.nodes.map((node) => node.id)).toEqual(["$entry", "intake", "specialist"]);
  expect(graph.nodes.find((node) => node.id === "intake")?.data).toMatchObject({ label: "intake", issueCount: 2, toolCount: 2, variableCount: 1 });
  expect(graph.nodes.find((node) => node.id === "intake")?.selected).toBe(true);
  expect(graph.edges.find((edge) => edge.id === "$entry-edge")).toMatchObject({ deletable: false, reconnectable: false });
  expect(graph.nodes.every((node) => node.deletable === false)).toBe(true);
  expect(JSON.stringify(editorFixture)).toBe(before);
});

test("drawing permits agent transfers to existing other participants only", () => {
  expect(canConnectParticipants(editorFixture, "intake", "specialist")).toBe(true);
  expect(canConnectParticipants(editorFixture, "intake", "$entry")).toBe(false);
  for (const [source, target] of [["$entry", "intake"], ["specialist", "intake"], ["intake", "intake"], ["intake", "missing"]]) {
    expect(canConnectParticipants(editorFixture, source!, target!)).toBe(false);
  }
  expect(canConnectParticipants({ ...editorFixture, readOnly: true }, "intake", "specialist")).toBe(false);
});

test("transfer drawing rejects humans without transfer admission and accepts implicit phone transfer admission", () => {
  const document = structuredClone(editorFixture);
  document.flowDefinition.participants.visitor = { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } };
  expect(canConnectParticipants(document, "intake", "visitor")).toBe(false);
  expect(canConnectParticipants(document, "intake", "caller")).toBe(false);
  document.flowDefinition.participants.visitor.connection = { service: "phone", mode: "dial", number: "+15550001000" };
  expect(canConnectParticipants(document, "intake", "visitor")).toBe(true);
});

test("agent cards count declared writable variables instead of permission sections", () => {
  const document = structuredClone(editorFixture);
  document.flowDefinition.call_variables = { sections: {
    contact: { schema: { type: "object", properties: { name: { type: "string" }, address: { type: "object", properties: { city: { type: "string" } } } } } },
    appointment: { schema: { type: "object", properties: { date: { type: "string" }, time: { type: "string" }, reason: { type: "string" } } } },
    routing: { schema: { type: "object", properties: { phone: { type: "string" } } } },
    empty: { schema: { type: "object" } },
  } };
  const agent = document.flowDefinition.participants.intake;
  if (agent.type !== "agent") throw new Error("Expected agent fixture");
  agent.description = "Long agent description";
  agent.variable_permissions = { contact: ["read", "write"], appointment: ["write", "read"], routing: ["read"], missing: ["read", "write"], empty: ["read", "write"] };
  const before = structuredClone(document);
  const card = canvasGraph(document).nodes.find((node) => node.id === "intake")!;
  expect(card.data).toMatchObject({ label: "intake", subtitle: "", variableCount: 5 });
  expect(document).toEqual(before);
});

test("agent cards omit the prompt fallback and do not count read-only variables", () => {
  const document = structuredClone(editorFixture);
  const agent = document.flowDefinition.participants.intake;
  if (agent.type !== "agent") throw new Error("Expected agent fixture");
  agent.variable_permissions = { appointment: ["read"] };
  const graph = canvasGraph(document);
  expect(graph.nodes.find((node) => node.id === "intake")?.data).toMatchObject({ subtitle: "", variableCount: 0 });
});

test("human cards show only their name whether or not a saved description exists", () => {
  const document = structuredClone(editorFixture);
  for (const description of ["Appointment specialist", undefined]) {
    document.flowDefinition.participants.specialist!.description = description;
    const graph = canvasGraph(document);
    expect(graph.nodes.find((node) => node.id === "specialist")?.data).toMatchObject({ label: "specialist", subtitle: "" });
    expect(graph.nodes.find((node) => node.id === "$entry")?.data.subtitle).toBe("Incoming · caller");
  }
});

test("canvas labels follow current names while graph identity stays on refs", () => {
  const document = structuredClone(editorFixture);
  document.flowDefinition.participants.specialist!.name = "Billing desk";
  document.flowDefinition.participants.caller!.name = "Front desk";
  const graph = canvasGraph(document, "specialist");
  expect(graph.nodes.find((node) => node.id === "specialist")?.data).toMatchObject({ label: "Billing desk" });
  expect(graph.nodes.find((node) => node.id === "$entry")?.data.subtitle).toBe("Incoming · Front desk");
  expect(graph.nodes.find((node) => node.id === "specialist")).toMatchObject({ id: "specialist" });
  expect(graph.edges.find((edge) => edge.id === "transfer:intake:specialist")).toMatchObject({ source: "intake", target: "specialist", ariaLabel: "Transfer from intake to Billing desk" });
  expect(graph.edges.find((edge) => edge.id === "$entry-edge")).toMatchObject({ ariaLabel: "Entry to intake" });
});

test("edge accessible names use effective names and stay identifiable when dangling", () => {
  const document = structuredClone(editorFixture);
  document.flowDefinition.participants.intake!.name = "Reception";
  const graph = canvasGraph(document);
  expect(graph.edges.find((edge) => edge.id === "transfer:intake:specialist")).toMatchObject({ ariaLabel: "Transfer from Reception to specialist" });
  const dangling = structuredClone(editorFixture);
  dangling.flowDefinition.participants.intake = { type: "agent", prompt: "Help.", transfers: ["constructor"] };
  const danglingGraph = canvasGraph(dangling);
  expect(danglingGraph.edges.find((edge) => edge.id === "transfer:intake:constructor")).toMatchObject({ source: "intake", target: "constructor", ariaLabel: "Transfer from intake to constructor" });
});

test("selection highlights only the active node's incoming and outgoing connections", () => {
  const document = structuredClone(editorFixture);
  document.flowDefinition.participants.triage = { type: "agent", prompt: "Route the caller.", transfers: ["intake", "specialist"] };
  const edges = (id: string | null) => canvasGraph(document, id).edges;
  const active = edges("intake");
  const blue = { stroke: "var(--primary)", strokeWidth: 3 };
  expect(active.find(edge => edge.id === "transfer:triage:intake")).toMatchObject({ label: "incoming", style: blue });
  expect(active.find(edge => edge.id === "transfer:intake:specialist")).toMatchObject({ label: "outgoing", style: blue });
  expect(active.find(edge => edge.id === "$entry-edge")).toMatchObject({ style: blue, deletable: false });
  expect(active.find(edge => edge.id === "transfer:triage:specialist")).toMatchObject({
    label: "transfer", style: { stroke: "var(--muted-foreground)" },
  });
  expect(edges("specialist").find(edge => edge.id === "transfer:intake:specialist")?.label).toBe("incoming");
  expect(edges(null).every(edge => edge.style?.stroke === "var(--muted-foreground)")).toBe(true);
});

test("the built-in transfer tool counts once only when destinations exist", () => {
  const document = structuredClone(editorFixture);
  const intake = document.flowDefinition.participants.intake;
  if (intake.type !== "agent") throw new Error("Expected an agent");
  const count = () => canvasGraph(document).nodes.find(node => node.id === "intake")!.data.toolCount;
  intake.transfers = [];
  expect(count()).toBe(1);
  intake.transfers = ["specialist", "billing"];
  expect(count()).toBe(2);
});

test("the Entry card follows staff times and its locked backup edge", () => {
  const doc = structuredClone(editorFixture);
  doc.flowDefinition.incoming_call = {caller:"caller",handled_by:"desk",phone_handler:{fallback:"second"}};
  doc.flowDefinition.participants.desk = {type:"human",name:"Librarian",connection:{service:"office",mode:"dial",number:"201",ring_timeout_ms:20000}};
  doc.flowDefinition.participants.second = {type:"human",name:"Backup librarian",connection:{service:"office",mode:"dial",number:"202",ring_timeout_ms:15000}};
  const graph = canvasGraph(doc);
  expect(graph.nodes[0]?.data.route).toEqual({primary:"Librarian · 20s",fallback:"Backup librarian · 15s"});
  expect(graph.edges.find(e=>e.id==="$entry-backup")).toMatchObject({source:"$entry",target:"second",deletable:false,reconnectable:false,ariaLabel:"If unanswered, call Backup librarian"});
  expect(new Set(graph.nodes.map(n=>JSON.stringify(n.position))).size).toBe(graph.nodes.length);
  delete doc.flowDefinition.participants.desk.connection.ring_timeout_ms;
  expect(canvasGraph(doc).nodes[0]?.data.route?.primary).toBe("Librarian · 30s");
});

test("a missing staff connection stays repairable", () => {
  const doc = structuredClone(editorFixture);
  doc.flowDefinition.incoming_call = {caller:"caller",handled_by:"specialist",phone_handler:{}};
  Reflect.deleteProperty(doc.flowDefinition.participants.specialist!,"connection");
  expect(canvasGraph(doc).nodes[0]?.data.route?.primary).toBe("specialist");
});

test("malformed route fields cannot prevent repair", () => {
  const doc = structuredClone(editorFixture);
  doc.flowDefinition.incoming_call = {caller:"caller",handled_by:"specialist",phone_handler:{}};
  const invalid = {toString:null};
  Reflect.set(doc.flowDefinition.incoming_call.phone_handler!, "fallback", invalid);
  const target = doc.flowDefinition.participants.specialist!;
  if (target.type === "human") Reflect.set(target.connection,"ring_timeout_ms",invalid);
  expect(canvasGraph(doc).nodes[0]?.data.route?.fallback).toBe("Choose a backup");
  expect(doc.flowDefinition.incoming_call.phone_handler?.fallback).toBe(invalid);
});
