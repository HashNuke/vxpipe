import { act, cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { ServiceSetupModal } from "./ServiceSetupModal";

afterEach(cleanup);

test.each([
  {kind: "platform"} as const,
  {kind: "tenant", tenantKey: "demo", tenantName: "Demo"} as const,
])("Cartesia saves a private key for the selected scope: %j", (scope) => {
  const submit = vi.fn();
  render(<ServiceSetupModal state={{provider: "cartesia", status: "idle"}} scope={scope} onClose={vi.fn()} onSelect={vi.fn()} onSubmit={submit} onTest={vi.fn()} />);
  expect(screen.getByRole("dialog", {name: "Cartesia"})).toBeVisible();
  expect(screen.getByText("Text-to-speech")).toBeVisible();
  expect(screen.getByText("Speech-to-text")).toBeVisible();
  expect(screen.getByLabelText("API key")).toHaveAttribute("type", "password");
  expect(screen.getByRole("button", {name: "Test credentials"})).toHaveAttribute("aria-disabled", "true");
  fireEvent.change(screen.getByLabelText("API key"), {target: {value: "synthetic-cartesia"}});
  fireEvent.click(screen.getByRole("button", {name: "Save"}));
  expect(submit).toHaveBeenCalledWith({provider: "cartesia", values: {apiKey: "synthetic-cartesia"}});
});

test.each([
  {kind: "platform"} as const,
  {kind: "tenant", tenantKey: "demo", tenantName: "Demo"} as const,
])("ElevenLabs saves its single private key for the selected scope: %j", (scope) => {
  const submit = vi.fn();
  render(<ServiceSetupModal state={{provider: "elevenlabs", status: "idle"}} scope={scope} onClose={vi.fn()} onSelect={vi.fn()} onSubmit={submit} onTest={vi.fn()} />);
  expect(screen.getByRole("dialog", {name: "ElevenLabs"})).toBeVisible();
  expect(screen.getByText("Text-to-speech")).toBeVisible();
  expect(screen.getByText("Speech-to-text")).toBeVisible();
  expect(screen.getByText("Speech-to-speech")).toBeVisible();
  expect(screen.getByLabelText("API key")).toHaveAttribute("type", "password");
  expect(screen.getByRole("button", {name: "Test credentials"})).toHaveAttribute("aria-disabled", "true");
  fireEvent.change(screen.getByLabelText("API key"), {target: {value: "synthetic-elevenlabs"}});
  fireEvent.click(screen.getByRole("button", {name: "Save"}));
  expect(submit).toHaveBeenCalledWith({provider: "elevenlabs", values: {apiKey: "synthetic-elevenlabs"}});
});

test("credential dialog keeps only its edit actions", () => {
  render(
    <ServiceSetupModal
      state={{ provider: "deepgram", status: "idle" }}
      connections={[{ provider: "deepgram", status: "connected", source: "platform" }]}
      scope={{ kind: "platform" }}
      onClose={vi.fn()}
      onSelect={vi.fn()}
      onSubmit={vi.fn()}
      onTest={vi.fn(async () => ({ status: "valid" as const }))}
    />,
  );

  const actions = within(screen.getByRole("group", { name: "Credential actions" }));
  for (const name of ["Cancel", "Test credentials", "Save"]) {
    expect(actions.getByRole("button", { name })).toBeVisible();
  }
  expect(screen.queryByRole("button", { name: /Remove/ })).not.toBeInTheDocument();
});

test("credential testing shows progress on the leftmost action until the result arrives", async () => {
  let finishTest!: (result: { status: "valid" }) => void;
  const result = new Promise<{ status: "valid" }>((resolve) => { finishTest = resolve; });
  const props = {
    scope: { kind: "platform" } as const,
    onClose: vi.fn(),
    onSelect: vi.fn(),
    onSubmit: vi.fn(),
    onTest: vi.fn(() => result),
  };
  const { rerender } = render(<ServiceSetupModal {...props} state={{ provider: "deepgram", status: "idle" }} />);
  const actions = within(screen.getByRole("group", { name: "Credential actions" }));
  const testButton = actions.getByRole("button", { name: "Test credentials" });

  fireEvent.change(screen.getByLabelText("API key"), { target: { value: "synthetic-key" } });
  fireEvent.click(testButton);
  rerender(<ServiceSetupModal {...props} state={{ provider: "deepgram", status: "testing" }} />);

  expect(actions.getByRole("button", { name: "Testing credentials" })).toBe(testButton);
  expect(actions.getAllByRole("button")).toEqual([
    testButton, actions.getByRole("button", { name: "Cancel" }), actions.getByRole("button", { name: "Save" }),
  ]);
  expect(testButton).toBeDisabled();
  expect(testButton.querySelector("svg")).toBeVisible();
  expect(screen.queryByText("Testing credentials with Deepgram…")).not.toBeInTheDocument();

  await act(async () => {
    rerender(<ServiceSetupModal {...props} state={{ provider: "deepgram", status: "idle" }} />);
    finishTest({ status: "valid" });
  });
  expect(actions.getByRole("button", { name: "Test credentials" })).toBeEnabled();
  expect(screen.getByText("Credentials tested successfully.")).toBeVisible();
});

test.each([
  { saved: false, publicKey: false, overriding: false },
  { saved: true, publicKey: false, overriding: false },
  { saved: true, publicKey: true, overriding: false },
  { saved: true, publicKey: true, overriding: true },
])("masks only saved fields when editing: %j", ({ saved, publicKey, overriding }) => {
  render(
    <ServiceSetupModal
      state={{ provider: "telnyx", status: "idle", overriding }}
      connections={
        saved
          ? [{
              provider: "telnyx",
              status: "connected",
              source: overriding ? "platform" : "tenant",
              telephonyPublicKeyConfigured: publicKey,
            }]
          : []
      }
      scope={{ kind: "tenant", tenantKey: "demo", tenantName: "Demo" }}
      publicOrigin="http://localhost:4000"
      onClose={vi.fn()}
      onSelect={vi.fn()}
      onSubmit={vi.fn()}
    />,
  );
  const apiInput = screen.getByLabelText("API key") as HTMLInputElement;
  const publicInput = screen.getByLabelText("Public key") as HTMLInputElement;
  expect(apiInput.placeholder).toBe(saved && !overriding ? "••••••••" : "");
  expect(publicInput.placeholder).toBe(
    saved && publicKey && !overriding ? "••••••••" : "",
  );
  expect(apiInput).toHaveValue("");
  expect(publicInput).toHaveValue("");
});

test("Soniox submits a masked key and selected project region", () => {
  const submit = vi.fn();
  render(<ServiceSetupModal state={{provider: "soniox", status: "idle"}} scope={{kind: "platform"}} onClose={vi.fn()} onSelect={vi.fn()} onSubmit={submit} onTest={vi.fn()} />);
  expect(screen.getByLabelText("API key")).toHaveAttribute("type", "password");
  fireEvent.change(screen.getByLabelText("API key"), {target: {value: "fixture"}});
  expect(screen.queryByLabelText("Service name")).not.toBeInTheDocument();
  fireEvent.change(screen.getByLabelText("Project region"), {target: {value: "jp"}});
  fireEvent.click(screen.getByRole("button", {name: "Save"}));
  expect(submit).toHaveBeenCalledWith({provider: "soniox", values: {apiKey: "fixture", region: "jp"}});
});

test("Inworld sends the copied credential unchanged from its masked field", () => {
  const submit = vi.fn();
  render(<ServiceSetupModal state={{provider: "inworld", status: "idle"}} scope={{kind: "platform"}} onClose={vi.fn()} onSelect={vi.fn()} onSubmit={submit} onTest={vi.fn()} />);
  expect(screen.queryByLabelText("Service name")).not.toBeInTheDocument();
  expect(screen.queryByText(/Paste the complete Base64 credential/)).not.toBeInTheDocument();
  const input = screen.getByLabelText("API key");
  expect(input).toHaveAttribute("type", "password");
  fireEvent.change(input, {target: {value: "Zml4dHVyZQ=="}});
  fireEvent.click(screen.getByRole("button", {name: "Save"}));
  expect(submit).toHaveBeenCalledWith({provider: "inworld", values: {apiKey: "Zml4dHVyZQ=="}});
});

test("Sarvam sends the copied credential unchanged from its masked field", () => {
  const submit = vi.fn();
  render(<ServiceSetupModal state={{provider: "sarvam", status: "idle"}} scope={{kind: "platform"}} onClose={vi.fn()} onSelect={vi.fn()} onSubmit={submit} onTest={vi.fn()} />);
  expect(screen.getByText("Speech-to-text")).toBeVisible();
  expect(screen.getByText("Text-to-speech")).toBeVisible();
  expect(screen.queryByText("LLM")).not.toBeInTheDocument();
  expect(screen.queryByLabelText("Service name")).not.toBeInTheDocument();
  expect(screen.queryByText(/Use an API subscription key from the/)).not.toBeInTheDocument();
  const input = screen.getByLabelText("API key");
  expect(input).toHaveAttribute("type", "password");
  fireEvent.change(input, {target: {value: "Zml4dHVyZQ=="}});
  fireEvent.click(screen.getByRole("button", {name: "Save"}));
  expect(submit).toHaveBeenCalledWith({provider: "sarvam", values: {apiKey: "Zml4dHVyZQ=="}});
});

test.each([
  {kind: "platform"} as const,
  {kind: "tenant", tenantKey: "demo", tenantName: "Demo"} as const,
])("AssemblyAI saves a private key for the selected scope: %j", (scope) => {
  const submit = vi.fn();
  render(<ServiceSetupModal state={{provider: "assemblyai", status: "idle"}} scope={scope} onClose={vi.fn()} onSelect={vi.fn()} onSubmit={submit} onTest={vi.fn()} />);
  expect(screen.getByRole("dialog", {name: "AssemblyAI"})).toBeVisible();
  const region = screen.getByRole("combobox", {name: "Region"});
  expect(within(region).getAllByRole("option").filter(option => !option.hasAttribute("disabled")).map(option => option.textContent)).toEqual(["United States", "European Union"]);
  fireEvent.change(region, {target: {value: "eu"}});
  expect(screen.getByText("Text-to-speech")).toBeVisible();
  expect(screen.getByText("Speech-to-text")).toBeVisible();
  expect(screen.getByLabelText("API key")).toHaveAttribute("type", "password");
  expect(screen.getByRole("button", {name: "Test credentials"})).toHaveAttribute("aria-disabled", "true");
  fireEvent.change(screen.getByLabelText("API key"), {target: {value: "synthetic-assemblyai"}});
  fireEvent.click(screen.getByRole("button", {name: "Save"}));
  expect(submit).toHaveBeenCalledWith({provider: "assemblyai", values: {apiKey: "synthetic-assemblyai", region: "eu"}});
});

test("Mistral saves its masked key without a service name", () => {
  const submit = vi.fn();
  render(<ServiceSetupModal state={{provider: "mistral", status: "idle"}} scope={{kind: "platform"}} onClose={vi.fn()} onSelect={vi.fn()} onSubmit={submit} />);
  expect(screen.queryByLabelText("Service name")).not.toBeInTheDocument();
  const key = screen.getByLabelText("API key");
  expect(key).toHaveAttribute("type", "password");
  fireEvent.change(key, {target: {value: "fixture"}});
  fireEvent.click(screen.getByRole("button", {name: "Save"}));
  expect(submit).toHaveBeenCalledWith({provider: "mistral", values: {apiKey: "fixture"}});
});

test("MiniMax saves its key without a service name", () => {
  const onSubmit = vi.fn();
  render(<ServiceSetupModal state={{provider: "minimax", status: "idle"}} scope={{kind: "platform"}} onClose={vi.fn()} onSelect={vi.fn()} onSubmit={onSubmit} />);
  expect(screen.getByRole("dialog", {name: "MiniMax"})).toBeVisible();
  fireEvent.change(screen.getByRole("combobox", {name: "Region"}), {target: {value: "global"}});
  expect(screen.queryByLabelText("Service name")).not.toBeInTheDocument();
  fireEvent.change(screen.getByLabelText("API key"), {target: {value: "synthetic-minimax"}});
  fireEvent.click(screen.getByRole("button", {name: "Save"}));
  expect(onSubmit).toHaveBeenCalledWith({provider: "minimax", values: {apiKey: "synthetic-minimax", region: "global"}});
});

test("replacing a MiniMax key keeps the name out of the credential form", () => {
  const submit = vi.fn();
  render(<ServiceSetupModal
    state={{provider: "minimax", status: "idle"}}
    scope={{kind: "platform"}}
    bindingName="narration"
    connections={[{provider: "minimax", status: "connected", source: "platform"}]}
    onClose={vi.fn()} onSelect={vi.fn()} onSubmit={submit}
  />);
  expect(screen.queryByLabelText("Service name")).not.toBeInTheDocument();
  const key = screen.getByLabelText("API key");
  expect(key).toHaveValue("");
  expect(key).toHaveAttribute("placeholder", "••••••••");
  fireEvent.change(screen.getByRole("combobox", {name: "Region"}), {target: {value: "cn"}});
  fireEvent.change(key, {target: {value: "synthetic-replacement"}});
  fireEvent.click(screen.getByRole("button", {name: "Save"}));
  expect(submit).toHaveBeenCalledWith({provider: "minimax", values: {apiKey: "synthetic-replacement", region: "cn"}});
});

test("Fish Audio saves a named binding and locks the name during rotation", () => {
  const submit = vi.fn();
  const props = { state: {provider: "fish_audio", status: "idle"} as const, scope: {kind: "platform"} as const, onClose: vi.fn(), onSelect: vi.fn(), onSubmit: submit };
  const {unmount} = render(<ServiceSetupModal {...props} />);
  expect(screen.getByLabelText("API key")).toHaveAttribute("type", "password");
  fireEvent.change(screen.getByLabelText("Service name"), {target: {value: "speech"}});
  fireEvent.change(screen.getByLabelText("API key"), {target: {value: "synthetic-key"}});
  fireEvent.click(screen.getByRole("button", {name: "Save"}));
  expect(submit).toHaveBeenCalledWith({provider: "fish_audio", name: "speech", values: {apiKey: "synthetic-key"}});
  unmount();
  render(<ServiceSetupModal {...props} bindingName="speech" connections={[{provider: "fish_audio", status: "connected", savedFields: ["apiKey"]}]} />);
  expect(screen.getByLabelText("Service name")).toBeDisabled();
  expect(screen.getByLabelText("Service name")).toHaveValue("speech");
  expect(screen.getByLabelText("API key")).toHaveValue("");
});
