import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { MediaPolicyFieldsView } from "./media-policy-fields";

afterEach(cleanup);

test("entry recording is controlled separately from call recording", () => {
  const onEntry = vi.fn();
  const onRecord = vi.fn();
  render(<MediaPolicyFieldsView path={["media_policy"]} participant={false} readOnly={false}
    recording="on" transcript="allow" entryRecording onEntry={onEntry} onRecord={onRecord} onTranscript={vi.fn()} />);
  fireEvent.click(screen.getByRole("checkbox", { name: "Record during Entry" }));
  expect(onEntry).toHaveBeenCalledWith(false);
  expect(onRecord).not.toHaveBeenCalled();
});
