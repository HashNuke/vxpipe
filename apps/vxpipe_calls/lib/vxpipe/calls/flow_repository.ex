defmodule Vxpipe.Calls.FlowRepository do
  @moduledoc "Persistence port for immutable flows and deployment routes."

  alias Vxpipe.Calls.{FlowRevision, ParticipantRoute, TelephonyRoute}

  @type context :: term()

  @callback list_number_assignments(context(), String.t(), [String.t()]) ::
              {:ok, [map()]} | {:error, term()}
  @optional_callbacks list_number_assignments: 3

  @callback find_by_original_name(context(), String.t(), String.t()) ::
              {:ok, [String.t()]} | {:error, term()}
  @optional_callbacks find_by_original_name: 3

  @callback allocate_id(context()) :: {:ok, String.t()} | {:error, term()}

  @doc "Greatest generated participant number in a tenant's saved source history up to a revision."
  @callback participant_key_floor(context(), String.t(), String.t(), non_neg_integer()) ::
              {:ok, non_neg_integer()} | {:error, term()}
  @optional_callbacks participant_key_floor: 4

  @callback next_revision(context(), String.t(), String.t()) ::
              {:ok, pos_integer()} | {:error, term()}
  @callback insert_revision(
              context(),
              String.t(),
              FlowRevision.t(),
              [ParticipantRoute.t()],
              %{String.t() => String.t()}
            ) :: {:ok, FlowRevision.t()} | {:error, term()}
  @callback fetch_revision(context(), String.t(), String.t(), pos_integer()) ::
              {:ok, FlowRevision.t()} | {:error, :not_found}
  @callback fetch_published_revision(context(), String.t(), String.t()) ::
              {:ok, FlowRevision.t()} | {:error, :not_found | :flow_not_published}
  @doc """
  Voice summary rows for one flow. Entries are maps with atom keys
  `:field_key`, `:provider`, `:credential_name`, `:voice_id`, `:summary` and
  `:updated_at`.
  """
  @callback fetch_voice_summaries(context(), String.t(), String.t()) ::
              {:ok, [map()]} | {:error, term()}
  @callback upsert_voice_summary(context(), String.t(), String.t(), pos_integer(), map()) ::
              :ok | {:error, term()}
  @callback update_validation_errors(context(), String.t(), String.t(), pos_integer(), [map()]) ::
              :ok | {:error, term()}
  @callback publish_revision(context(), String.t(), String.t(), pos_integer(), DateTime.t()) ::
              {:ok, FlowRevision.t()} | {:error, term()}
  @callback resolve_route(context(), String.t(), String.t()) ::
              {:ok, ParticipantRoute.t()} | {:error, :route_unavailable}
  @callback resolve_telephony_route(
              context(),
              {:tenant, String.t()},
              String.t(),
              String.t()
            ) :: {:ok, TelephonyRoute.t()} | {:error, :route_unavailable}
end
