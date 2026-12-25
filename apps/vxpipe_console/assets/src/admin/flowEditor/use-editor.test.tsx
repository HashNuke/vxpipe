import { act, renderHook, waitFor } from "@testing-library/react";
import { expect, test, vi } from "vitest";
import { editorFixture } from "./editorFixtures";
import type { EditorResult, EditorSnapshot } from "./editor-state";
import { useEditor, type ExecuteEditorRequest } from "./use-editor";

const snapshot: EditorSnapshot = { document: structuredClone(editorFixture), saved: { flowId: "appointments", revision: 3, publishedRevision: null } };
snapshot.document.flowDefinition.defaults = {
  model_type: "llm",
  capabilities: {
    model_inference: { provider: "google", model: "gemini-2.5-flash" },
    text_to_speech: { provider: "morse", model: "morse" },
    speech_to_text: { provider: "morse", model: "morse" },
  },
};
function deferred() {
  let resolve!: (value: EditorResult) => void;
  const promise = new Promise<EditorResult>((done) => { resolve = done; });
  return { promise, resolve };
}

test("duplicate clicks send one exact snapshot and completion preserves newer edits", async () => {
  const request = deferred();
  const execute = vi.fn(() => request.promise);
  const { result } = renderHook(() => useEditor(snapshot, execute));
  act(() => { result.current.save(); result.current.save(); });
  expect(execute).toHaveBeenCalledTimes(1);
  expect(execute.mock.calls[0]).toEqual([{ id: 1, action: "save", flowDefinition: snapshot.document.flowDefinition, flowId: "appointments", revision: 3 }, expect.any(AbortSignal)]);
  act(() => result.current.edit({ ...snapshot.document, flowDefinition: { ...snapshot.document.flowDefinition, name: "New edit" } }));
  await act(async () => request.resolve({ status: 201, revision: 4 }));
  expect(result.current.state.document.flowDefinition.name).toBe("New edit");
  expect(result.current.state.saved?.revision).toBe(4);
  expect(result.current.dirty).toBe(true);
});

test("client-blocked actions never reach the transport", () => {
  const execute = vi.fn();
  const { result } = renderHook(() => useEditor(snapshot, execute));
  act(() => result.current.edit({ ...snapshot.document, flowDefinition: { ...snapshot.document.flowDefinition, name: "x".repeat(257) } }));
  act(() => result.current.save());
  expect(execute).not.toHaveBeenCalled();
  expect(result.current.state.feedback.toast?.message).toBe("Fix 1 issue before saving");
});

test.each(["throw", "reject"])("a transport %s keeps edits and retry uses the latest draft", async (failure) => {
  const execute = vi.fn((): Promise<EditorResult> => {
    if (failure === "throw") throw new Error("Transport unavailable");
    return Promise.reject(new Error("Transport unavailable"));
  });
  const { result } = renderHook(() => useEditor(snapshot, execute));
  act(() => result.current.save());
  await waitFor(() => expect(result.current.state.feedback.toast?.action).toBe("retry"));
  execute.mockResolvedValue({ status: 201, revision: 4 });
  act(() => result.current.edit({ ...snapshot.document, flowDefinition: { ...snapshot.document.flowDefinition, name: "Retry this" } }));
  await act(async () => result.current.retry());
  expect(execute).toHaveBeenCalledTimes(2);
  expect(execute).toHaveBeenLastCalledWith(expect.objectContaining({ flowDefinition: expect.objectContaining({ name: "Retry this" }) }), expect.any(AbortSignal));
  expect(result.current.dirty).toBe(false);
});

test("reload aborts pending work and ignores its late success", async () => {
  const request = deferred();
  const execute = vi.fn<ExecuteEditorRequest>(() => request.promise);
  const { result } = renderHook(() => useEditor(snapshot, execute));
  act(() => result.current.save());
  const signal = execute.mock.calls[0]![1];
  act(() => result.current.load({ ...snapshot, saved: { ...snapshot.saved!, revision: 8 } }));
  expect(signal.aborted).toBe(true);
  await act(async () => request.resolve({ status: 201, revision: 4 }));
  expect(result.current.state.saved?.revision).toBe(8);
  expect(result.current.state.feedback.toast).toBeNull();
});

test("unmount aborts a publish save; late success cannot publish or redirect", async () => {
  const request = deferred();
  const execute = vi.fn<ExecuteEditorRequest>(() => request.promise);
  const expired = vi.fn();
  const { result, unmount } = renderHook(() => useEditor({ document: snapshot.document }, execute, expired));
  act(() => result.current.publish());
  unmount();
  expect(execute.mock.calls[0]![1].aborted).toBe(true);
  await act(async () => request.resolve({ status: 201, flowId: "created", revision: 1 }));
  expect(expired).not.toHaveBeenCalled();
  expect(execute).toHaveBeenCalledTimes(1);
});

test("session expiry notifies the host once and keeps the draft available", async () => {
  const execute = vi.fn(async () => ({ status: 401 }));
  const expired = vi.fn();
  const { result } = renderHook(() => useEditor(snapshot, execute, expired));
  act(() => result.current.edit({ ...snapshot.document, flowDefinition: { ...snapshot.document.flowDefinition, name: "Retain me" } }));
  await act(async () => result.current.save());
  act(() => result.current.save());
  expect(expired).toHaveBeenCalledTimes(1);
  expect(execute).toHaveBeenCalledTimes(1);
  expect(result.current.state.document.flowDefinition.name).toBe("Retain me");
});

test("invalid-request defects are logged without source or backend reason text", async () => {
  const log = vi.spyOn(console, "error").mockImplementation(() => {});
  try {
    const execute = vi.fn(async () => ({ status: 400, error: { code: "invalid_request", reason: "Do not log backend payloads" } }));
    const { result } = renderHook(() => useEditor(snapshot, execute));
    await act(async () => result.current.save());
    expect(log).toHaveBeenCalledExactlyOnceWith("Flow editor sent an invalid request.", { action: "save" });
  } finally { log.mockRestore(); }
});

test("Publish saves the clicked draft then publishes its returned revision, preserving subsequent edits", async () => {
  const save = deferred();
  const execute = vi.fn<ExecuteEditorRequest>().mockImplementationOnce(() => save.promise).mockResolvedValueOnce({ status: 200, revision: 4 });
  const { result } = renderHook(() => useEditor(snapshot, execute));
  act(() => result.current.edit({ ...snapshot.document, flowDefinition: { ...snapshot.document.flowDefinition, defaults: { model_type: "llm", capabilities: { ...snapshot.document.flowDefinition.defaults?.capabilities, text_to_speech: { provider: "elevenlabs", model: "eleven_flash_v2_5", credential_name: "elevenlabs", options: { voice: "JBFqnCBsd6RMkjVDRZzb" } } } }, participants: { ...snapshot.document.flowDefinition.participants, __entry__: { type: "entry", opening: { type: "text", text: "Welcome." } } } } }));
  act(() => { result.current.publish(); result.current.publish(); });
  expect(execute).toHaveBeenCalledTimes(1);
  expect(execute.mock.calls[0]![0]).toMatchObject({ action: "save", flowDefinition: { participants: { __entry__: { opening: { text: "Welcome." } } } } });
  act(() => result.current.edit({ ...result.current.state.document, flowDefinition: { ...result.current.state.document.flowDefinition, name: "Next draft" } }));
  await act(async () => save.resolve({ status: 201, revision: 4 }));
  await waitFor(() => expect(result.current.state.saved?.publishedRevision).toBe(4));
  expect(execute.mock.calls[1]![0]).toMatchObject({ action: "publish", flowId: "appointments", revision: 4, flowDefinition: { name: snapshot.document.flowDefinition.name } });
  expect(result.current.state.document.flowDefinition.name).toBe("Next draft");
  expect(result.current.dirty).toBe(true);
});

test.each([{}, { status: 422 }, { status: 201 }])("failed or malformed save never advances to publication: %j", async failure => {
  const execute = vi.fn<ExecuteEditorRequest>().mockResolvedValue(failure);
  const { result } = renderHook(() => useEditor({ document: snapshot.document }, execute));
  await act(async () => result.current.publish());
  expect(execute).toHaveBeenCalledTimes(1);
  expect(result.current.state.saved).toBeUndefined();
  expect(result.current.dirty).toBe(true);
});

test("Publish on a new flow uses its assigned server identity", async () => {
  const execute = vi.fn<ExecuteEditorRequest>().mockResolvedValueOnce({ status: 201, flowId: "created", revision: 1 }).mockResolvedValueOnce({ status: 200, flowId: "created", revision: 1 });
  const { result } = renderHook(() => useEditor({ document: snapshot.document }, execute));
  await act(async () => result.current.publish());
  expect(execute.mock.calls.map(([request]) => request.action)).toEqual(["save", "publish"]);
  expect(result.current.state.saved).toEqual({ flowId: "created", revision: 1, publishedRevision: 1 });
});

test("a spoken Entry opening with speech-to-speech defaults and a call voice saves and publishes", async () => {
  const conflict = structuredClone(snapshot);
  conflict.document.flowDefinition.defaults = {
    model_type: "speech_to_speech",
    capabilities: {
      speech_to_speech: { provider: "google", model: "voice" },
      text_to_speech: { provider: "morse", model: "morse" },
      speech_to_text: { provider: "morse", model: "morse" },
    },
  };
  conflict.document.flowDefinition.participants.__entry__ = { type: "entry", opening: { type: "text", text: "Welcome" } };
  const execute = vi.fn<ExecuteEditorRequest>().mockResolvedValue({status: 201, revision: 4});
  const {result} = renderHook(() => useEditor(conflict, execute));
  await act(async () => result.current.save());
  expect(execute).toHaveBeenCalledTimes(1);
  expect(execute.mock.calls[0]![0].flowDefinition.participants.__entry__?.opening).toEqual({ type: "text", text: "Welcome" });
  expect(result.current.state.clientIssues.filter((i) => JSON.stringify(i.path) === JSON.stringify(["participants", "__entry__", "opening"]))).toEqual([]);
});
