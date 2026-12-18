defmodule Vxpipe.Calls.FlowPreviewLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Calls.FlowPreview

  @moduletag :laws
  # The repository supplies the requested revision and head for the authorized tenant.
  laws "only the requested head can be prepared" do
    law(head(), expects: FlowPreview.pinned?(2, 2, 2))
    law(stale(), expects: not FlowPreview.pinned?(1, 1, 2))
    law(mismatch(), expects: not FlowPreview.pinned?(2, 1, 2))
    law(fallback(), expects: not FlowPreview.pinned?(1, 2, 2))
  end

  # Participant and tool checks separately narrow the compiled graph.
  laws "preview requires diagnostic incoming web transport without webhook dispatch" do
    law(web(), expects: FlowPreview.isolated?(true, true, true, true))
    law(ordinary(), expects: not FlowPreview.isolated?(false, true, true, true))
    law(outgoing(), expects: not FlowPreview.isolated?(true, false, true, true))
    law(carrier(), expects: not FlowPreview.isolated?(true, true, false, true))
    law(webhook(), expects: not FlowPreview.isolated?(true, true, true, false))
  end
end
