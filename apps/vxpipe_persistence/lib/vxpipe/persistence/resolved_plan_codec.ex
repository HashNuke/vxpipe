defmodule Vxpipe.Persistence.ResolvedPlanCodec do
  @moduledoc false

  alias Vxpipe.CallEngine.Flow.TransferPolicy
  alias Vxpipe.CallEngine.ResolvedCallPlan

  @legacy_struct_modules %{
    Vxpipe.CallEngine.CallDefinition => Vxpipe.CallEngine.Flow,
    Vxpipe.CallEngine.CallDefinition.CallVariables => Vxpipe.CallEngine.Flow.CallVariables,
    Vxpipe.CallEngine.CallDefinition.Capabilities => Vxpipe.CallEngine.Flow.Capabilities,
    Vxpipe.CallEngine.CallDefinition.CapabilityRequirements =>
      Vxpipe.CallEngine.Flow.CapabilityRequirements,
    Vxpipe.CallEngine.CallDefinition.CapabilitySelection =>
      Vxpipe.CallEngine.Flow.CapabilitySelection,
    Vxpipe.CallEngine.CallDefinition.ConnectionIntent => Vxpipe.CallEngine.Flow.ConnectionIntent,
    Vxpipe.CallEngine.CallDefinition.MediaPolicy => Vxpipe.CallEngine.Flow.MediaPolicy,
    Vxpipe.CallEngine.CallDefinition.NumberFromVariable =>
      Vxpipe.CallEngine.Flow.NumberFromVariable,
    Vxpipe.CallEngine.CallDefinition.OpeningAudio => Vxpipe.CallEngine.Flow.OpeningAudio,
    Vxpipe.CallEngine.CallDefinition.Participant => Vxpipe.CallEngine.Flow.Participant,
    Vxpipe.CallEngine.CallDefinition.ToolSelection => Vxpipe.CallEngine.Flow.ToolSelection,
    Vxpipe.CallEngine.CallDefinition.ToolVisibility => Vxpipe.CallEngine.Flow.ToolVisibility,
    Vxpipe.CallEngine.CallDefinition.TransferHistory => Vxpipe.CallEngine.Flow.TransferHistory,
    Vxpipe.CallEngine.CallDefinition.TransferPolicy => Vxpipe.CallEngine.Flow.TransferPolicy,
    Vxpipe.CallEngine.CallDefinition.VariablePermissions =>
      Vxpipe.CallEngine.Flow.VariablePermissions,
    Vxpipe.CallEngine.CallDefinition.VariableSchema => Vxpipe.CallEngine.Flow.VariableSchema,
    Vxpipe.CallEngine.CallDefinition.VariableSection => Vxpipe.CallEngine.Flow.VariableSection,
    Vxpipe.CallEngine.CallDefinition.WaitSounds => Vxpipe.CallEngine.Flow.WaitSounds,
    Vxpipe.CallEngine.DefinitionCompiler => Vxpipe.CallEngine.FlowCompiler,
    Vxpipe.CallEngine.ResolvedCallPlan => Vxpipe.CallEngine.ResolvedCallPlan,
    Vxpipe.CallEngine.ResolvedCallPlan.CallVariables =>
      Vxpipe.CallEngine.ResolvedCallPlan.CallVariables,
    Vxpipe.CallEngine.ResolvedCallPlan.Capabilities =>
      Vxpipe.CallEngine.ResolvedCallPlan.Capabilities,
    Vxpipe.CallEngine.ResolvedCallPlan.MediaPolicy =>
      Vxpipe.CallEngine.ResolvedCallPlan.MediaPolicy,
    Vxpipe.CallEngine.ResolvedCallPlan.OpeningAudio =>
      Vxpipe.CallEngine.ResolvedCallPlan.OpeningAudio,
    Vxpipe.CallEngine.ResolvedCallPlan.Participant =>
      Vxpipe.CallEngine.ResolvedCallPlan.Participant,
    Vxpipe.CallEngine.ResolvedCallPlan.ToolBinding =>
      Vxpipe.CallEngine.ResolvedCallPlan.ToolBinding,
    Vxpipe.CallEngine.ResolvedCallPlan.ToolVisibility =>
      Vxpipe.CallEngine.ResolvedCallPlan.ToolVisibility,
    Vxpipe.CallEngine.ResolvedCallPlan.VariableSection =>
      Vxpipe.CallEngine.ResolvedCallPlan.VariableSection,
    Vxpipe.CallEngine.Tool.ParticipantTransfer.Binding =>
      Vxpipe.CallEngine.Tool.ParticipantTransfer.Binding,
    Vxpipe.CallEngine.Tool.ParticipantTransfer.Request =>
      Vxpipe.CallEngine.Tool.ParticipantTransfer.Request
  }

  @legacy_field_renames %{
    Vxpipe.CallEngine.ResolvedCallPlan => %{
      definition_id: :flow_id,
      definition_revision: :flow_revision
    },
    Vxpipe.CallEngine.CallDefinition.Participant => %{definition_key: :flow_key},
    Vxpipe.CallEngine.ResolvedCallPlan.Participant => %{definition_key: :flow_key},
    Vxpipe.CallEngine.Tool.ParticipantTransfer.Binding => %{
      source_definition_key: :source_flow_key
    },
    Vxpipe.CallEngine.Tool.ParticipantTransfer.Request => %{
      source_definition_key: :source_flow_key,
      destination_definition_key: :destination_flow_key
    }
  }

  @spec encode(ResolvedCallPlan.t()) :: binary()
  # Older releases decode with binary_to_term(:safe) and do not know new atoms.
  # Both recovery_destination and tenant_timezone encode as string keys.
  def encode(%ResolvedCallPlan{} = plan) do
    {timezone, without_tz} = Map.pop(plan, :tenant_timezone, "UTC")

    encoded_policy =
      case Map.get(without_tz, :transfer_policy) do
        %TransferPolicy{} = policy ->
          {destination, stored} = Map.pop(policy, :recovery_destination)

          if is_nil(destination),
            do: stored,
            else: Map.put(stored, "recovery_destination", destination)

        other ->
          other
      end

    stored =
      without_tz
      |> Map.put(:transfer_policy, encoded_policy)
      |> Map.put("tenant_timezone", timezone)

    :erlang.term_to_binary(stored, [:deterministic])
  end

  @spec decode(binary()) :: {:ok, ResolvedCallPlan.t()} | {:error, :invalid_stored_call_plan}
  def decode(encoded) when is_binary(encoded) do
    ResolvedCallPlan.ensure_data_loaded!()

    case encoded |> :erlang.binary_to_term([:safe]) |> normalize() do
      %ResolvedCallPlan{} = plan -> {:ok, Map.put_new(plan, :credential_bindings, nil)}
      _invalid -> {:error, :invalid_stored_call_plan}
    end
  rescue
    ArgumentError -> {:error, :invalid_stored_call_plan}
  end

  defp normalize(%{__struct__: module} = value) do
    normalized_module = Map.get(@legacy_struct_modules, module, module)
    field_renames = Map.get(@legacy_field_renames, module, %{})

    value
    |> Map.to_list()
    |> Enum.map(fn {key, nested} ->
      normalized_key = Map.get(field_renames, key, key)
      {normalized_key, normalize_struct_field(module, normalized_key, nested)}
    end)
    |> Map.new()
    |> Map.put(:__struct__, normalized_module)
    |> normalize_reference_defaults(normalized_module)
  end

  defp normalize(value) when is_map(value) do
    Map.new(value, fn {key, nested} -> {key, normalize(nested)} end)
  end

  defp normalize(value) when is_list(value), do: Enum.map(value, &normalize/1)

  defp normalize(value), do: value

  defp normalize_reference_defaults(value, TransferPolicy) do
    {destination, fields} = Map.pop(value, "recovery_destination")
    Map.put_new(fields, :recovery_destination, destination)
  end

  defp normalize_reference_defaults(value, Vxpipe.CallEngine.Telephony.ServiceReference),
    do: value |> Map.put_new(:credential_owner, nil) |> Map.put_new(:credential_name, nil)

  defp normalize_reference_defaults(value, ResolvedCallPlan) do
    {timezone, fields} = Map.pop(value, "tenant_timezone")

    fields
    |> Map.put_new(:tenant_timezone, timezone || "UTC")
    |> Map.put_new(:direction, :incoming)
    |> Map.put_new(:ring_timeout_ms, nil)
    |> Map.put_new(:agent_protocol, nil)
    |> Map.put_new(:decisions, nil)
    |> Map.delete(:opening_audio)
  end

  defp normalize_reference_defaults(
         value,
         Vxpipe.CallEngine.ResolvedCallPlan.Capabilities
       ),
       do: value |> Map.put_new(:speech_to_speech, nil) |> Map.delete(:output_speech_to_text)

  defp normalize_reference_defaults(value, Vxpipe.CallEngine.Flow.Capabilities),
    do:
      value
      |> Map.put_new(:speech_to_speech, nil)
      |> Map.delete(:output_speech_to_text)
      |> Map.put_new(:decisions, nil)

  defp normalize_reference_defaults(value, Vxpipe.CallEngine.ResolvedCallPlan.Participant),
    do:
      value
      |> Map.put_new(:guardrails, %Vxpipe.CallEngine.Flow.Guardrails{})
      |> Map.put_new(:opening, nil)
      |> Map.put_new(:opening_voice_path, nil)
      |> Map.put_new(:outbound_from, nil)

  defp normalize_reference_defaults(value, Vxpipe.CallEngine.Flow.ConnectionIntent),
    do: Map.put_new(value, :caller_id, nil)

  defp normalize_reference_defaults(value, Vxpipe.CallEngine.Flow.Participant),
    do: Map.put_new(value, :guardrails, %Vxpipe.CallEngine.Flow.Guardrails{})

  defp normalize_reference_defaults(value, _module), do: value

  defp normalize_struct_field(
         Vxpipe.CallEngine.Tool.ParticipantTransfer.Binding,
         :targets,
         targets
       )
       when is_map(targets) do
    targets
    |> normalize()
    |> Map.new(fn {key, target} -> {key, normalize_transfer_target(target)} end)
  end

  defp normalize_struct_field(_module, _key, nested), do: normalize(nested)

  defp normalize_transfer_target(%{definition_key: key} = target) do
    target
    |> Map.put_new(:flow_key, key)
    |> Map.delete(:definition_key)
  end

  defp normalize_transfer_target(target), do: target
end
