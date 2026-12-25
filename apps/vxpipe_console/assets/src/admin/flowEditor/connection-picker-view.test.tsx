import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { editorFixture } from "./editorFixtures";
import { ConnectionPicker, ConnectionPickerView } from "./connection-picker";
import { Headphones } from "lucide-react";

afterEach(cleanup);

test("the keyboard opens the projected connections and delegates selection", () => {
  const select = vi.fn();
  const setOpen = vi.fn();
  const picker = (open: boolean) => <ConnectionPickerView open={open} setOpen={setOpen} label="Incoming connection" readOnly={false} unavailable={false}
    options={[{ id: "browser", icon: Headphones, provider: "WebRTC", detail: "Browser audio", select }]} />;
  const { rerender } = render(picker(false));
  fireEvent.keyDown(screen.getByRole("combobox"), { key: "ArrowDown" });
  expect(setOpen).toHaveBeenCalledWith(true);
  rerender(picker(true));
  const search = screen.getByPlaceholderText("Search connections…");
  fireEvent.change(search, { target: { value: "web" } });
  fireEvent.click(screen.getByRole("option"));
  expect(select).toHaveBeenCalledOnce();
  // The popover stays mounted during its closing animation.
  expect(search).toHaveValue("");
});

test("the saved Asterisk account stays selected when a phone service is named sip-0", () => {
  const document = structuredClone(editorFixture);
  const caller = document.flowDefinition.participants.caller;
  if (caller?.type !== "human") throw new Error("Missing human caller");
  const id = "d0c10000-1234-4321-8000-098765432100";
  const service = "asterisk_" + id;
  caller.connection = { service, mode: "receive", connection_type: "sip", sip_credential_id: id };
  render(<ConnectionPicker document={document} onChange={vi.fn()} participantKey="caller"
    services={[{ key: "sip-0", name: "Team", provider: "telnyx" }]}
    accounts={[{ id, service, name: "Library", extension: "2001" }]} />);
  expect(screen.getByRole("combobox")).toHaveTextContent("Library");
});
