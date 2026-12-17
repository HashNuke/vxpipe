defmodule Vxpipe.Console.SIPCallDirectoryTest do
  use ExUnit.Case, async: true

  test "public call row identifies the pinned local account and excludes SIP headers" do
    row = %{
      id: "call",
      flow_id: "flow",
      flow_name: "Library",
      flow_revision: 2,
      state: :ended,
      direction: :incoming,
      phone_number: "1001",
      local_account_name: "Library",
      local_extension: "2001",
      created_at: ~U[2026-09-17 01:00:00Z],
      raw_headers: "discard"
    }

    public = Vxpipe.Console.CallDirectoryPayload.call(row)
    assert public.local_account_name == "Library"
    assert public.local_extension == "2001"
    refute Map.has_key?(public, :raw_headers)
  end
end
