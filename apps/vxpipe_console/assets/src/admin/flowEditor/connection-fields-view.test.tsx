import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { ConnectionFieldsView } from "./connection-fields";

afterEach(cleanup);

test("outgoing destinations allow fixed or request numbers without a second connection control", () => {
  const onNumber = vi.fn();
  const onNumberSource = vi.fn();
  render(<ConnectionFieldsView participantKey="caller" readOnly={false} outgoing
    numberSource="fixed" number="+15550001000" sections={[]} variables={[]} onNumber={onNumber}
    onNumberSource={onNumberSource} onSection={vi.fn()} onVariable={vi.fn()} />);
  expect(screen.queryByRole("radio")).toBeNull();
  fireEvent.change(screen.getByRole("textbox"), { target: { value: "+15550001001" } });
  expect(onNumber).toHaveBeenCalledWith("+15550001001");
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Number source" }), { key: "ArrowDown" });
  expect(screen.queryByRole("option", { name: "Call variable" })).toBeNull();
  fireEvent.click(screen.getByRole("option", { name: "Outgoing request (to)" }));
  expect(onNumberSource).toHaveBeenCalledWith("request");
});
