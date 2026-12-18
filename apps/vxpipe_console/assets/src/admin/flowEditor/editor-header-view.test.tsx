import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { FlowEditorHeaderView } from "./editor-header";

afterEach(cleanup);

test("publish availability is independent of the displayed issue count", () => {
  const onPublish = vi.fn();
  render(<FlowEditorHeaderView backHref="/flows" issueCount={1} publicationStatus="Draft"
    onPublish={onPublish} onShowIssues={vi.fn()} onSaveDraft={vi.fn()} onEditFlowName={vi.fn()}
    disabled={false} draftDisabled={false} publishDisabled={false} />);
  fireEvent.click(screen.getByRole("button", { name: "Publish" }));
  expect(onPublish).toHaveBeenCalledOnce();
});
