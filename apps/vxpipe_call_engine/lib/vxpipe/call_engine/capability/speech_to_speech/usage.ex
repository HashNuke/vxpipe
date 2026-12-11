defmodule Vxpipe.CallEngine.Capability.SpeechToSpeech.Usage do
  @moduledoc """
  Per-turn usage observations for one agent-owned STS allocation.

  Each settled STS turn produces exactly one `:speech_to_speech` observation
  carrying the locally measured egress duration. Only locally measured
  quantities are reported; provider-reported token counts are never inferred
  from audio bytes.

  Historical `:output_speech_to_text` observations remain readable through
  `Vxpipe.CallEngine.Usage.Observation`; this module no longer emits them.
  """

  alias Vxpipe.CallEngine.Id
  alias Vxpipe.CallEngine.Usage.{Attribution, Measurement, Observation, ProviderContext}

  @type context :: %{
          required(:tenant_id) => String.t(),
          required(:call_id) => String.t(),
          required(:room_id) => String.t(),
          required(:incarnation_id) => String.t(),
          required(:participant_id) => String.t(),
          optional(:activation_id) => String.t() | nil,
          optional(:provider) => ProviderContext.t()
        }

  def normalize_context(nil, _identity), do: nil

  def normalize_context(context, identity) when is_list(context) do
    normalize_context(Map.new(context), identity)
  end

  def normalize_context(context, identity) when is_map(context) do
    context =
      context
      |> Map.put_new(:tenant_id, Map.get(identity, :tenant_id))
      |> Map.put_new(:room_id, Map.get(identity, :room_id))
      |> Map.put_new(:incarnation_id, Map.get(identity, :incarnation_id))

    if is_binary(Map.get(context, :call_id)) and is_binary(Map.get(context, :participant_id)) and
         is_binary(Map.get(context, :tenant_id)) do
      context
    else
      nil
    end
  end

  def normalize_context(_context, _identity), do: nil

  @spec turn_observations(map(), map(), reference(), atom(), non_neg_integer()) ::
          [Observation.t()]
  def turn_observations(context, descriptor, provider_turn, outcome, egress_ms)
      when is_map(context) and is_reference(provider_turn) and is_integer(egress_ms) and
             egress_ms >= 0 do
    with {:ok, provider} <- provider_context(context, descriptor),
         {:ok, attribution} <- attribution(context),
         {:ok, measurement} <- egress_measurement(egress_ms),
         {:ok, observation} <-
           Observation.new(
             id: Id.generate(:turn),
             tenant_id: context.tenant_id,
             call_id: context.call_id,
             attempt_id: inspect(provider_turn),
             capability: :speech_to_speech,
             provider: provider,
             attribution: attribution,
             measurement: measurement,
             outcome: outcome,
             observed_at: DateTime.utc_now(:microsecond)
           ) do
      [observation]
    else
      _invalid -> []
    end
  end

  defp provider_context(%{provider: %ProviderContext{} = provider}, _descriptor),
    do: {:ok, provider}

  defp provider_context(_context, %{usage_identity: %{provider: provider, model: model}}) do
    ProviderContext.new(name: to_string(provider), model: to_string(model))
  end

  defp provider_context(_context, _descriptor), do: :error

  defp attribution(context) do
    Attribution.new(
      room_id: Map.get(context, :room_id),
      incarnation_id: Map.get(context, :incarnation_id),
      participant_id: Map.get(context, :participant_id),
      activation_id: Map.get(context, :activation_id)
    )
  end

  defp egress_measurement(ms) do
    Measurement.new(
      component: "egress_audio",
      unit: :milliseconds,
      quantity: ms,
      mode: :delta,
      status: :final,
      provenance: :locally_measured
    )
  end
end
