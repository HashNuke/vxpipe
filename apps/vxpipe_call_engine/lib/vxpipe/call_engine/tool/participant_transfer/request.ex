defmodule Vxpipe.CallEngine.Tool.ParticipantTransfer.Request do
  @moduledoc false

  alias Vxpipe.CallEngine.AgentActivationSupervisor
  alias Vxpipe.CallEngine.Tool.Context
  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Binding

  @derive {Inspect, only: [:source_flow_key, :destination_flow_key]}
  @enforce_keys [
    :tenant_id,
    :room_id,
    :incarnation_id,
    :source_flow_key,
    :source_participant_id,
    :source_activation_id,
    :source_capability,
    :caller_participant_id,
    :connection_id,
    :command_id,
    :correlation_id,
    :tool_call_id,
    :destination_flow_key,
    :destination_participant_id,
    :reason
  ]
  defstruct @enforce_keys ++
              [
                trigger: :model,
                announcement: nil,
                attachment: nil,
                native_turn: nil,
                request_origin: nil,
                transfer_admission: nil,
                destination_generation: nil
              ]

  @type t :: %__MODULE__{
          tenant_id: String.t(),
          room_id: String.t(),
          incarnation_id: String.t(),
          source_flow_key: String.t(),
          source_participant_id: String.t(),
          source_activation_id: String.t() | nil,
          source_capability: pid() | nil,
          trigger:
            :model | Vxpipe.CallEngine.KeypadPress.t() | Vxpipe.CallEngine.EntryHandoff.t(),
          caller_participant_id: String.t(),
          connection_id: String.t(),
          command_id: String.t(),
          correlation_id: String.t(),
          tool_call_id: String.t() | nil,
          destination_flow_key: String.t(),
          destination_participant_id: String.t(),
          announcement: nil | String.t(),
          attachment: reference() | nil,
          native_turn: String.t() | atom() | nil,
          request_origin: nil | :caller | :engine | :sts | :entry,
          reason: nil | String.t(),
          transfer_admission: nil | map(),
          destination_generation: nil | pos_integer()
        }

  @spec new(Binding.t(), map(), Context.t()) :: {:ok, t()} | {:error, :rejected}
  def new(%Binding{} = binding, arguments, %Context{} = context) when is_map(arguments) do
    with {:ok, target, reason, announcement} <- resolve_arguments(binding, arguments),
         true <- context.agent_participant_id == binding.source_participant_id,
         tool_call_id when is_binary(tool_call_id) <- context.tool_call_id,
         source_capability when is_pid(source_capability) <-
           source_capability(context, binding) do
      {:ok,
       %__MODULE__{
         tenant_id: context.tenant_id,
         room_id: context.room_id,
         incarnation_id: context.incarnation_id,
         source_flow_key: binding.source_flow_key,
         source_participant_id: binding.source_participant_id,
         source_activation_id: binding.source_activation_id,
         source_capability: source_capability,
         caller_participant_id: context.source_participant_id,
         connection_id: context.connection_id,
         attachment: context.attachment,
         command_id: context.command_id,
         correlation_id: context.correlation_id,
         tool_call_id: tool_call_id,
         destination_flow_key: target.flow_key,
         destination_participant_id: target.participant_id,
         announcement: announcement,
         native_turn: context.native_turn,
         request_origin: Map.get(context, :request_origin),
         reason: reason
       }}
    else
      _invalid_or_stale -> {:error, :rejected}
    end
  end

  def new(%Binding{}, _arguments, %Context{}), do: {:error, :rejected}

  @spec resolve_arguments(Binding.t(), map()) ::
          {:ok, Binding.target(), String.t() | nil, String.t() | nil} | {:error, :rejected}
  def resolve_arguments(%Binding{} = binding, arguments) when is_map(arguments) do
    with {:ok, announcement, rest} <- Vxpipe.CallEngine.Tool.Announcement.extract(arguments),
         {:ok, destination} <- destination(rest),
         {:ok, target} <- Map.fetch(binding.targets, destination),
         {:ok, reason} <- reason(rest, target) do
      {:ok, target, reason, announcement}
    else
      _invalid -> {:error, :rejected}
    end
  end

  defp source_capability(%Context{source_capability: capability}, _binding)
       when is_pid(capability),
       do: capability

  defp source_capability(_context, binding),
    do: AgentActivationSupervisor.whereis_child(binding.source_activation_id, :coordinator)

  defp destination(%{"destination" => destination}) when is_binary(destination),
    do: {:ok, destination}

  defp destination(_arguments), do: {:error, :rejected}

  defp reason(%{"destination" => _destination, "reason" => reason} = arguments, %{
         reason_required: true
       })
       when map_size(arguments) == 2 and is_binary(reason) do
    trimmed = String.trim(reason)

    if trimmed != "" and String.length(reason) <= 1_024 do
      {:ok, trimmed}
    else
      {:error, :rejected}
    end
  end

  defp reason(%{"destination" => _destination} = arguments, %{reason_required: false})
       when map_size(arguments) == 1,
       do: {:ok, nil}

  defp reason(_arguments, _target), do: {:error, :rejected}
end
