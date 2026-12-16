defmodule Vxpipe.CallEngine.Tool.PlatformCatalog do
  @moduledoc false

  alias Vxpipe.CallEngine.Tool.{CurrentTime, GetDatetime, Hangup, Idle}

  @tools %{
    "get_current_time" => CurrentTime,
    "get_datetime" => GetDatetime,
    "hangup" => Hangup,
    "idle" => Idle
  }

  @spec fetch(String.t()) :: {:ok, module()} | :error
  def fetch("data_request"), do: {:ok, Vxpipe.CallEngine.Tool.DataRequest}
  def fetch(name) when is_binary(name), do: Map.fetch(@tools, name)

  @spec definitions() :: [Vxpipe.CallEngine.Tool.Definition.t()]
  def definitions,
    do:
      @tools |> Enum.map(fn {_name, action} -> action.definition() end) |> Enum.sort_by(& &1.name)

  @spec action?(term()) :: boolean()
  def action?(Vxpipe.CallEngine.Tool.DataRequest), do: true
  def action?(action) when is_atom(action), do: action in Map.values(@tools)
  def action?(_action), do: false
end
