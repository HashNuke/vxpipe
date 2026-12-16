defmodule Vxpipe.CallEngine.TestLookupAction do
  @moduledoc "Runs room admission and tool completion without contacting an external receiver."
  @behaviour Vxpipe.CallEngine.Tool
  alias Vxpipe.CallEngine.RoomAuthority.DataWait
  alias Vxpipe.CallEngine.Tool.{Context, DataRequest}

  @impl true
  def definition, do: %{DataRequest.definition() | name: "lookup_test"}

  @impl true
  def execute(%{}, %Context{} = context) do
    case DataWait.request(context) do
      {:dispatch, attempt} ->
        if context.tool_call_id == "earliest" do
          send(__MODULE__, {:reserved, attempt.id, self()})

          receive do
            :release -> :ok
          after
            2_000 -> raise "no release"
          end
        end

        {:ok, DataRequest.result(attempt)}

      {:ok, status} ->
        {:ok, DataRequest.result(status)}

      error ->
        error
    end
  end
end
