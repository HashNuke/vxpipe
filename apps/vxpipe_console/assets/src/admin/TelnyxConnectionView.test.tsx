import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { TelnyxConnectionView } from "./TelnyxConnectionDialog";

afterEach(cleanup);

test("a voice application override can be offered independently of credential changes", () => {
  const override = vi.fn();
  render(<TelnyxConnectionView
    credentials={{ inherited: true, savedFields: [] }}
    application={{ platform: true, value: "shared", invalid: false, override }}
    pending={false} testing={false} saving={false} onClose={vi.fn()} onSave={vi.fn()}
  />);
  expect(screen.queryByRole("button", { name: "Override credentials" })).toBeNull();
  const field = screen.getByLabelText("Voice API application ID");
  expect(field).toHaveAttribute("readonly");
  fireEvent.click(screen.getByRole("button", { name: "Override voice application" }));
  expect(override).toHaveBeenCalledOnce();
  expect(field).toHaveFocus();
});
