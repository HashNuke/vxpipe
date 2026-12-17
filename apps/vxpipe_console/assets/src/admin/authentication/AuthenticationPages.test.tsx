import {
  cleanup,
  fireEvent,
  render,
  screen,
  waitFor,
} from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { AuthPage } from "./AuthPage";
import { ResetPasswordPage } from "./ResetPasswordPage";
import { roles, users } from "./fixtures";

afterEach(cleanup);

test("an upgraded installation asks for its local setup proof", async () => {
  const submit = vi.fn().mockResolvedValue({});
  render(<AuthPage mode="setup" proofRequired onSubmit={submit} />);
  fireEvent.change(screen.getByLabelText("Email"), { target: { value: "owner@example.test" } });
  fireEvent.change(screen.getByLabelText("Password"), { target: { value: "an example passphrase" } });
  fireEvent.change(screen.getByLabelText("Confirm password"), { target: { value: "an example passphrase" } });
  fireEvent.change(screen.getByLabelText("Local setup proof"), { target: { value: "local-proof" } });
  fireEvent.click(screen.getByRole("button", { name: /Create Superadmin account/ }));
  await waitFor(() => expect(submit).toHaveBeenCalledWith("owner@example.test", "an example passphrase", "local-proof"));
});

test("local recovery asks for proof and confirmed replacement password", async () => {
  const submit = vi.fn().mockResolvedValue({});
  render(<AuthPage mode="recover" onSubmit={submit} />);

  expect(screen.getByRole("heading", { name: "Recover Superadmin access" })).toBeVisible();
  fireEvent.change(screen.getByLabelText("Email"), { target: { value: "owner@example.test" } });
  fireEvent.change(screen.getByLabelText("Password"), { target: { value: "an example passphrase" } });
  fireEvent.change(screen.getByLabelText("Confirm password"), { target: { value: "an example passphrase" } });
  fireEvent.change(screen.getByLabelText("Recovery token"), { target: { value: "local-proof" } });
  fireEvent.click(screen.getByRole("button", { name: /Recover access/ }));

  await waitFor(() => expect(submit).toHaveBeenCalledWith("owner@example.test", "an example passphrase", "local-proof"));
});
test("password reset validates confirmation before calling the supplied action", async () => {
  const reset = vi.fn().mockResolvedValue({});
  render(
    <ResetPasswordPage
      actorRole={roles[0]}
      targetRole={roles[1]}
      user={users[1]}
      onReset={reset}
      onNavigate={() => undefined}
    />,
  );
  fireEvent.change(screen.getByLabelText("New password"), {
    target: { value: "an example passphrase" },
  });
  fireEvent.change(screen.getByLabelText("Confirm password"), {
    target: { value: "a different passphrase" },
  });
  fireEvent.click(screen.getByRole("button", { name: "Set password" }));
  expect(screen.getByRole("alert")).toHaveTextContent("Passwords do not match");
  expect(reset).not.toHaveBeenCalled();
  fireEvent.change(screen.getByLabelText("Confirm password"), {
    target: { value: "an example passphrase" },
  });
  fireEvent.click(screen.getByRole("button", { name: "Set password" }));
  await waitFor(() => expect(reset).toHaveBeenCalledOnce());
  await waitFor(() =>
    expect(screen.getByLabelText("New password")).toHaveValue(""),
  );
});
