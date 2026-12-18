import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { ConnectionFieldsView } from "./connection-fields";

afterEach(cleanup);

test("phone fields report edits and picker intent with only projected values", () => {
  const onNumber = vi.fn();
  const onPhone = vi.fn();
  render(<ConnectionFieldsView participantKey="caller" readOnly={false} web={false} incoming={false} outgoing
    serviceName="Demo" numberSource="fixed" number="+15550001000" showCallerId={false} callerIdChoice=""
    sections={[]} variables={[]} onNumber={onNumber} onPhone={onPhone} onWeb={vi.fn()} onCallerId={vi.fn()}
    onNumberSource={vi.fn()} onSection={vi.fn()} onVariable={vi.fn()} onCallerIdChoice={vi.fn()} />);
  expect(screen.getByRole("radio", { name: "Web" })).toBeDisabled();
  fireEvent.change(screen.getByRole("textbox"), { target: { value: "+15550001001" } });
  expect(onNumber).toHaveBeenCalledWith("+15550001001");
  fireEvent.click(screen.getByRole("radio", { name: "Phone" }));
  expect(onPhone).toHaveBeenCalledOnce();
});
