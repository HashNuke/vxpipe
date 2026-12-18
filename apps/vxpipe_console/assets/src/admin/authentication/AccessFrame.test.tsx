import { cleanup, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { AccessFrame } from "./AccessFrame";
import { roles, users } from "./fixtures";
import { accountLinks } from "./accountLinks";

afterEach(cleanup);

test("standalone account navigation only renders projected destinations", () => {
  const { rerender } = render(
    <AccessFrame email={users[4].email} links={accountLinks(roles[3])} path="/account">Content</AccessFrame>,
  );
  const nav = () => within(screen.getByRole("navigation", { name: "Account administration" }));
  expect(nav().getAllByRole("link").map(link => link.textContent)).toEqual(["Account"]);
  rerender(<AccessFrame email={users[0].email} links={accountLinks(roles[0])} path="/roles/new">Content</AccessFrame>);
  expect(nav().getAllByRole("link").map(link => link.textContent)).toEqual(["Users", "Roles", "Account"]);
  expect(nav().getByRole("link", { name: "Roles" })).toHaveAttribute("aria-current", "page");
});
