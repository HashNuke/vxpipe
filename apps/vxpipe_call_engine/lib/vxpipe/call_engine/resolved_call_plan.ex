defmodule Vxpipe.CallEngine.ResolvedCallPlan do
  @moduledoc """
  A self-contained immutable call plan pinned before live room startup.
  """

  alias Vxpipe.CallEngine.Flow.TransferPolicy

  alias Vxpipe.CallEngine.ResolvedCallPlan.{
    CallVariables,
    Capabilities,
    MediaPolicy,
    Participant,
    ToolBinding,
    ToolVisibility
  }

  @enforce_keys [
    :flow_id,
    :flow_revision,
    :schema_version,
    :tenant_id,
    :actor_id,
    :call_id,
    :room_id,
    :transport,
    :entry_caller,
    :entry_receiver,
    :media_policy,
    :participants,
    :transfer_policy,
    :call_variables,
    :tool_visibility,
    :max_duration_ms
  ]
  defstruct @enforce_keys ++
              [
                data_requests: %{},
                diagnostic: false,
                tenant_timezone: "UTC",
                credential_bindings: nil,
                agent_protocol: nil,
                decisions: nil,
                direction: :incoming,
                phone_handler: nil,
                ring_timeout_ms: nil,
                dtmf_source: :media_stream,
                wait_sounds: %Vxpipe.CallEngine.Flow.WaitSounds{},
                wait_sound_assets: nil
              ]

  # Safe external-term decoding can only use atoms already loaded in the VM.
  # These fixed data and enum owners describe the plan; never load names from stored bytes.
  @data_modules [
    __MODULE__,
    Participant,
    Capabilities,
    MediaPolicy,
    ToolBinding,
    Vxpipe.CallEngine.Flow.DataRequest,
    Vxpipe.CallEngine.Tool.DataRequest,
    Vxpipe.CallEngine.DataRequest.Plan,
    ToolVisibility,
    CallVariables,
    Vxpipe.CallEngine.ResolvedCallPlan.OpeningAudio,
    Vxpipe.CallEngine.ResolvedCallPlan.VariableSection,
    Vxpipe.CallEngine.Flow.Participant,
    Vxpipe.CallEngine.Flow.KeypadAction,
    Vxpipe.CallEngine.Flow.EntrySettings,
    Vxpipe.CallEngine.Flow.BriefingTemplate,
    Solid.Template,
    Solid.Parser.Loc,
    Solid.Text,
    Solid.Object,
    Solid.Filter,
    Solid.Variable,
    Solid.AccessLiteral,
    Solid.AccessVariable,
    Solid.Range,
    Solid.Literal,
    Solid.BinaryCondition,
    Solid.UnaryCondition,
    Vxpipe.CallEngine.Flow.Guardrails,
    Vxpipe.CallEngine.Flow.GuardrailQuestion,
    Vxpipe.CallEngine.Flow.Direction,
    Vxpipe.CallEngine.Flow.ConnectionIntent,
    Vxpipe.CallEngine.Flow.PhoneHandler,
    Vxpipe.CallEngine.Flow.NumberFromVariable,
    Vxpipe.CallEngine.Flow.CapabilitySelection,
    Vxpipe.CallEngine.Flow.ToolSelection,
    Vxpipe.CallEngine.Flow.ToolVisibility,
    Vxpipe.CallEngine.Flow.OpeningAudio,
    Vxpipe.CallEngine.Flow.TransferHistory,
    TransferPolicy,
    Vxpipe.CallEngine.Flow.VariablePermissions,
    Vxpipe.CallEngine.Flow.WaitSounds,
    Vxpipe.CallEngine.RemoteMCP.ResolvedTool,
    Vxpipe.CallEngine.WaitSounds.PreparedAssets,
    Vxpipe.CallEngine.Media.RoomFormat,
    Vxpipe.CallEngine.OpeningAudio.Asset,
    Vxpipe.CallEngine.OpeningAudio.WaveDecoder,
    Vxpipe.CallEngine.Tool.ParticipantTransfer.Binding,
    Vxpipe.CallEngine.Telephony.ServiceReference,
    Vxpipe.CallEngine.ProviderCredential,
    Vxpipe.CallEngine.FlowDefinitionCompiler,
    JSV.Root,
    JSV.Subschema,
    JSV.BooleanSchema,
    JSV.Ref,
    JSV.Vocabulary.V202012.Validation,
    JSV.Vocabulary.V202012.Applicator,
    MapSet
  ]
  @briefing_tag_modules Solid.Tag.default_tags()
                        |> Map.delete("render")
                        |> Map.values()
                        |> Enum.uniq()

  @doc false
  def ensure_data_loaded!,
    do: Enum.each(@data_modules ++ @briefing_tag_modules, &Code.ensure_loaded!/1)

  @doc false
  def data_module?(module), do: module in @data_modules or module in @briefing_tag_modules

  @doc "Participants with ordinary media, connection and inspection roles."
  def room_participants(plan), do: Map.delete(plan.participants, "__entry__")

  @doc "The selected keypad source. Plans predating source selection use the media stream."
  def dtmf_source(%{dtmf_source: source}), do: source
  def dtmf_source(_legacy_plan), do: :media_stream

  @doc "The explicitly pinned protocol, or legacy for plans predating this field."
  def agent_protocol(%{agent_protocol: snapshot}), do: snapshot
  def agent_protocol(_legacy_plan), do: nil

  @type t :: %__MODULE__{
          flow_id: String.t(),
          flow_revision: pos_integer(),
          schema_version: String.t(),
          tenant_id: String.t(),
          data_requests: map(),
          tenant_timezone: String.t(),
          credential_bindings: nil | %{{String.t(), String.t()} => map()},
          agent_protocol: map() | nil,
          decisions: nil | Vxpipe.CallEngine.Flow.CapabilitySelection.t(),
          actor_id: String.t(),
          call_id: String.t(),
          room_id: String.t(),
          transport: :web,
          diagnostic: boolean(),
          entry_caller: String.t(),
          entry_receiver: String.t(),
          direction: :incoming | :outgoing,
          phone_handler: Vxpipe.CallEngine.Flow.PhoneHandler.t() | nil,
          ring_timeout_ms: nil | pos_integer(),
          dtmf_source: :media_stream,
          wait_sounds: Vxpipe.CallEngine.Flow.WaitSounds.t(),
          wait_sound_assets: Vxpipe.CallEngine.WaitSounds.PreparedAssets.t() | nil,
          media_policy: MediaPolicy.t(),
          participants: %{String.t() => Participant.t()},
          transfer_policy: TransferPolicy.t(),
          call_variables: CallVariables.t(),
          tool_visibility: ToolVisibility.t(),
          max_duration_ms: pos_integer()
        }
end
