defmodule Vxpipe.Calls.FlowPage do
  @moduledoc "One bounded page of a tenant's flow summaries."

  alias Vxpipe.Calls.{FlowSummary, Tenant}

  @enforce_keys [:tenant, :flows, :page, :page_size, :total, :total_pages]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          tenant: Tenant.t(),
          flows: [FlowSummary.t()],
          page: pos_integer(),
          page_size: pos_integer(),
          total: non_neg_integer(),
          total_pages: non_neg_integer()
        }
end
