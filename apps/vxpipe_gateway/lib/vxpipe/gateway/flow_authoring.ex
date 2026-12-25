defmodule Vxpipe.Gateway.FlowAuthoring do
  @moduledoc false
  alias Vxpipe.Calls

  def authenticate(options, :operator, _tenant, secret),
    do: Calls.authenticate_operator(secret, options)

  def authenticate(options, :tenant, tenant, secret) do
    with {:ok, authority} <- Calls.authenticate_api_key(secret, options),
         :ok <- Calls.authorize_flows(authority, :write, tenant),
         do: {:ok, authority}
  end

  def providers(options, author, tenant, capability),
    do: Calls.list_providers(author, tenant, capability, options)

  def models(options, author, tenant, provider, capability),
    do: Calls.list_provider_models(author, tenant, provider, capability, options)

  def save(
        options,
        author,
        tenant,
        flow_definition,
        id,
        renames \\ %{},
        base_revision \\ nil,
        mentions_version \\ nil
      ) do
    options =
      if id,
        do: Keyword.put(options, :flow_id, id),
        else: Keyword.delete(options, :flow_id)

    options =
      if is_map(renames) and map_size(renames) > 0,
        do: Keyword.put(options, :participant_renames, renames),
        else: options

    options =
      if is_integer(base_revision) and base_revision > 0,
        do: Keyword.put(options, :base_revision, base_revision),
        else: options

    options =
      case mentions_version do
        1 -> Keyword.put(options, :prompt_mentions_version, 1)
        _ -> Keyword.delete(options, :prompt_mentions_version)
      end

    Calls.save_authorized_flow(author, tenant, flow_definition, options)
  end

  def publish(options, author, tenant, id, revision),
    do: Calls.publish_authorized_flow(author, tenant, id, revision, options)
end
