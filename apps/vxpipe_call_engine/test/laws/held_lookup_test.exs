defmodule Vxpipe.CallEngine.HeldLookupTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.CallEngine.Tool.InvocationRecord

  # The registry matches the connection and admits a single blocking work item.
  laws "a held clarification only reopens an interrupted ordinary lookup" do
    law(host(), expects: InvocationRecord.holdable?(:interrupted, :blocking, :running, :host))

    law(ready(),
      expects: InvocationRecord.holdable?(:interrupted, :blocking, :terminal_queued, :remote_mcp)
    )

    law(background(),
      expects: not InvocationRecord.holdable?(:interrupted, :non_blocking, :running, :host)
    )

    law(departure(),
      expects: not InvocationRecord.holdable?(:detached, :blocking, :running, :host)
    )

    law(consumed(),
      expects:
        not InvocationRecord.holdable?(:interrupted, :blocking, :completion_admitted, :host)
    )

    law(transfer(),
      expects:
        not InvocationRecord.holdable?(:interrupted, :blocking, :running, :participant_transfer)
    )
  end
end
