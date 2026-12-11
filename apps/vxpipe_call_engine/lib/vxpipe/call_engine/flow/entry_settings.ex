defmodule Vxpipe.CallEngine.Flow.EntrySettings do
  @moduledoc false

  alias Vxpipe.CallEngine.FlowValidation
  @code :invalid_flow
  @message "The flow is invalid."

  def parse(input, actions, path) do
    wait = Map.get(input, :wait_for_key_ms, 7000)
    no_key = Map.get(input, :on_no_key, "hangup")

    cond do
      actions == [] and Map.has_key?(input, :wait_for_key_ms) ->
        FlowValidation.invalid(
          @code,
          @message,
          path ++ ["wait_for_key_ms"],
          "requires keypad actions"
        )

      actions == [] and Map.has_key?(input, :on_no_key) ->
        FlowValidation.invalid(@code, @message, path ++ ["on_no_key"], "requires keypad actions")

      not is_integer(wait) or wait not in 1000..30000 ->
        FlowValidation.invalid(
          @code,
          @message,
          path ++ ["wait_for_key_ms"],
          "must be an integer between 1000 and 30000"
        )

      true ->
        with {:ok, policy} <-
               FlowValidation.enum(
                 no_key,
                 [hangup: "hangup", handoff: "handoff"],
                 @code,
                 @message,
                 path ++ ["on_no_key"]
               ) do
          {:ok, %{wait_for_key_ms: wait, on_no_key: policy}}
        end
    end
  end
end
