defmodule Vxpipe.Calls.CallSpecRepository do
  @moduledoc "Persistence port for immutable call_specs and deployment routes."

  alias Vxpipe.Calls.{CallSpecRevision, ParticipantRoute, TelephonyRoute}

  @type context :: term()

  @callback list_number_assignments(context(), String.t(), [String.t()]) ::
              {:ok, [map()]} | {:error, term()}
  @optional_callbacks list_number_assignments: 3

  @callback find_by_original_name(context(), String.t(), String.t()) ::
              {:ok, [String.t()]} | {:error, term()}
  @optional_callbacks find_by_original_name: 3

  @callback allocate_id(context()) :: {:ok, String.t()} | {:error, term()}

  @callback next_revision(context(), String.t(), String.t()) ::
              {:ok, pos_integer()} | {:error, term()}
  @callback insert_revision(
              context(),
              String.t(),
              CallSpecRevision.t(),
              [ParticipantRoute.t()],
              %{String.t() => String.t()}
            ) :: {:ok, CallSpecRevision.t()} | {:error, term()}
  @callback fetch_revision(context(), String.t(), String.t(), pos_integer()) ::
              {:ok, CallSpecRevision.t()} | {:error, :not_found}
  @callback fetch_published_revision(context(), String.t(), String.t()) ::
              {:ok, CallSpecRevision.t()} | {:error, :not_found | :call_spec_not_published}
  @doc """
  Voice summary rows for one call spec. Entries are maps with atom keys
  `:field_key`, `:provider`, `:credential_name`, `:voice_id`, `:summary` and
  `:updated_at`.
  """
  @callback fetch_voice_summaries(context(), String.t(), String.t()) ::
              {:ok, [map()]} | {:error, term()}
  @callback upsert_voice_summary(context(), String.t(), String.t(), pos_integer(), map()) ::
              :ok | {:error, term()}
  @callback publish_revision(context(), String.t(), String.t(), pos_integer(), DateTime.t()) ::
              {:ok, CallSpecRevision.t()} | {:error, term()}
  @callback resolve_route(context(), String.t(), String.t()) ::
              {:ok, ParticipantRoute.t()} | {:error, :route_unavailable}
  @callback resolve_telephony_route(
              context(),
              {:tenant, String.t()},
              String.t(),
              String.t()
            ) :: {:ok, TelephonyRoute.t()} | {:error, :route_unavailable}
end
