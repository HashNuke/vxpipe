defmodule Vxpipe.Persistence.TelephonyLegQuery do
  @moduledoc "Use the same pinned leg identity for admission and lifecycle updates."
  import Ecto.Query

  def for_claim(query, claim) do
    case key(claim.connection_type, claim.remote_attempt_id, claim.provider_call_leg_id) do
      {:direct, type, attempt} when is_binary(attempt) ->
        where(query, [leg], leg.connection_type == ^type and leg.remote_attempt_id == ^attempt)

      {:web, id} when is_binary(id) ->
        where(query, [leg], is_nil(leg.connection_type) and leg.provider_call_leg_id == ^id)

      _ ->
        where(query, false)
    end
  end

  @doc false
  def key(nil, nil, id), do: {:web, id}
  def key(nil, _, _), do: :invalid
  def key(type, attempt, _), do: {:direct, type, attempt}
end
