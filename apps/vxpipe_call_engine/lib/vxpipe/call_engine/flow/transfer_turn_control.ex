defmodule Vxpipe.CallEngine.Flow.TransferTurnControl do
  @moduledoc false

  alias Vxpipe.CallEngine.Error
  alias Vxpipe.CallEngine.Flow.CapabilityRequirements

  def issues(flow_definition) do
    # Caller activity is bound to the initial receiver for the life of the call.
    restricted =
      for {key, %{kind: :agent} = agent} <- flow_definition.participants,
          key != flow_definition.entry_receiver,
          %{kind: :speech_to_speech, selection: %{options: %{"turn_control" => mode}}} <-
            CapabilityRequirements.responses(agent, flow_definition),
          mode in ["external", "hybrid"],
          into: %{},
          do: {key, mode}

    edges =
      for {key, owner} <- Enum.sort_by(flow_definition.participants, &elem(&1, 0)),
          {target, path} <- transfer_edges(owner),
          do: {target, ["participants", key | path]}

    backup = Vxpipe.CallEngine.Flow.PhoneHandler.backup(flow_definition.phone_handler)

    for {target, path} <- [{backup, ["incoming_call", "phone_handler", "fallback"]} | edges],
        mode = Map.get(restricted, target) do
      reason =
        "#{target} uses #{mode} turn control. Only the initial handler can receive caller activity. Choose a provider-controlled destination."

      Error.new(
        :unsupported_call_plan,
        "The transfer destination cannot receive caller activity.",
        details: %{"path" => path, "target" => target, "reason" => reason}
      )
    end
  end

  defp transfer_edges(owner) do
    # Entry's transfers list is synthesized from its handler and keypad actions.
    allowlist =
      for {target, index} <- Enum.with_index(owner.transfers),
          owner.kind == :agent,
          do: {target, ["transfers", Integer.to_string(index)]}

    keypad =
      for %{type: :transfer} = action <- owner.keypad_actions do
        presser = if action.pressed_by == :caller, do: "caller", else: "self"
        {action.participant, ["keypad_actions", presser, action.key, "participant"]}
      end

    allowlist ++ keypad
  end
end
