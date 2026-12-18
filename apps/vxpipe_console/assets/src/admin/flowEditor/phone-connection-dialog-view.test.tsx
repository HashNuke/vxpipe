import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { PhoneConnectionDialogView } from "./phone-connection-dialog";

afterEach(cleanup);

test("failed inventory delegates retry without a phone number loader", () => {
  const retry = vi.fn();
  render(<PhoneConnectionDialogView dialogTitle="Phone connection" dialogDescription="Choose a number."
    fixed telnyx={false} eligible={[{ key: "demo", name: "Demo", provider: "twilio" }]} parent="demo"
    chooseService={vi.fn()} connectionType="websocket" logins={[]} chooseLogin={vi.fn()} showCallerMode={false}
    callerMode="" chooseCallerMode={vi.fn()} incomingNumber={undefined} callerIdMode={false} incoming
    inventory={{ search: "", changeSearch: vi.fn(), runSearch: vi.fn(), resultsKey: "demo", query: "",
      unavailable: false, number: "", error: true, retry, callerIdPicker: false, numbers: [], chooseNumber: vi.fn(),
      loading: false, checking: false, loadMore: undefined }}
    cannotSubmit submit={vi.fn()} onCancel={vi.fn()} />);
  expect(screen.getByRole("button", { name: "Assign number" })).toBeDisabled();
  fireEvent.click(screen.getByRole("button", { name: "Retry" }));
  expect(retry).toHaveBeenCalledOnce();
});
