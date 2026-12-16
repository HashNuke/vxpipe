defmodule Vxpipe.CallEngine.Flow.DataRequestLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.CallEngine.Flow.DataRequest
  @moduletag :laws

  # Flow validation reduces all participant grants to whether any writer exists.
  laws "Data request success section ownership" do
    law(reader_only(), expects: DataRequest.exclusive_read?(:read, false))
    law(foreign_writer(), expects: not DataRequest.exclusive_read?(:read, true))
    law(owner_writer(), expects: not DataRequest.exclusive_read?(:read_write, true))
    law(inaccessible(), expects: not DataRequest.exclusive_read?(nil, false))
  end
end
