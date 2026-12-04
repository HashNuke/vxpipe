defmodule Vxpipe.Calls.CallDirectoryPage do
  @moduledoc "One bounded page of tenant calls and bounded flow filter options."

  alias Vxpipe.Calls.{CallDirectorySummary, FlowFilter, Tenant}

  @enforce_keys [
    :tenant,
    :flows,
    :flows_truncated,
    :selected_flow_id,
    :calls,
    :page,
    :page_size,
    :total,
    :total_pages
  ]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          tenant: Tenant.t(),
          flows: [FlowFilter.t()],
          flows_truncated: boolean(),
          selected_flow_id: String.t() | nil,
          calls: [CallDirectorySummary.t()],
          page: pos_integer(),
          page_size: pos_integer(),
          total: non_neg_integer(),
          total_pages: non_neg_integer()
        }
end
