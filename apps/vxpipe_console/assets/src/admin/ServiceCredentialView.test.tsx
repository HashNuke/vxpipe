import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { ServiceCredentialView } from "./ServiceCredentialForm";

afterEach(cleanup);

test("the form renders supplied provider options and delegates changes and submission", () => {
  const change = vi.fn();
  const submit = vi.fn();
  const apiKey = vi.fn();
  const empty = { value: "", change: vi.fn() };
  render(<ServiceCredentialView provider="google" supportedProvider
    options={[{ value: "google", label: "Google" }, { value: "soniox", label: "Soniox" }]}
    onProvider={change} onSubmit={submit} submitLabel="Save" fields={{ apiKey: { value: "", change: apiKey },
      authToken: empty, accountSid: empty, publicKey: empty, baseUrl: empty, region: empty, serviceName: empty }}
  />);
  expect(screen.getAllByRole("option")).toHaveLength(2);
  fireEvent.change(screen.getByLabelText("Provider"), { target: { value: "soniox" } });
  expect(change).toHaveBeenCalledWith("soniox");
  fireEvent.change(screen.getByLabelText("API key"), { target: { value: "example" } });
  expect(apiKey).toHaveBeenCalledWith("example");
  fireEvent.click(screen.getByRole("button", { name: "Save" }));
  expect(submit).toHaveBeenCalledOnce();
});
