import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { VariableSchemaFieldsView } from "./variable-schema-fields";

afterEach(cleanup);

test("nested schema rendering delegates add and missing-required removal", () => {
  const add = vi.fn();
  const remove = vi.fn();
  render(<VariableSchemaFieldsView label="Record" path={["record"]} base="object" changeType={vi.fn()}
    onEnum={vi.fn()} properties={{ rows: [], add }} undeclared={[{ key: "missing", rename: vi.fn(), remove }]} />);
  fireEvent.click(screen.getByRole("button", { name: "Add Record field" }));
  expect(add).toHaveBeenCalledOnce();
  fireEvent.click(screen.getByRole("button", { name: "Remove required missing" }));
  expect(remove).toHaveBeenCalledOnce();
});
