import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { RoleSelect } from "./RoleSelect";
import { roles } from "./fixtures";
import { roleChoices } from "./userEditorDisplay";

afterEach(cleanup);

test("administrators can assign only custom roles but can see a protected account's role", () => {
  const props = { value: roles[0].id, onChange: vi.fn() };
  const { rerender } = render(
    <RoleSelect {...props} roles={roleChoices(roles[1], roles, true)} value={roles[2].id} />,
  );
  expect(screen.getAllByRole("option").map(option => option.textContent))
    .toEqual(roles.filter(role => !role.kind).map(role => role.name));
  rerender(<RoleSelect {...props} roles={roleChoices(roles[1], roles, false)} readOnly />);
  expect(screen.getByText("Superadmin")).toBeVisible();
  expect(screen.queryByRole("combobox")).toBeNull();
});
