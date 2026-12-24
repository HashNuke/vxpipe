defmodule Vxpipe.Console.MCPOAuthPreparation do
  @moduledoc "Runs bounded protocol preparation and projects its private result for Calls persistence."
  @behaviour Vxpipe.Calls.MCPOAuthPreparation

  @impl true
  def resolve_target(options, tenant, input),
    do: Vxpipe.Console.MCPConnectionTarget.resolve(options, tenant, input)

  @impl true
  def prepare_target(options, tenant, input, origin, %{directory_entry: nil, endpoint: endpoint}),
    do: prepare(options, tenant, Map.put(input, "endpoint", endpoint), origin)

  def prepare_target(options, tenant, input, origin, %{directory_entry: entry}) do
    run(options, tenant, fn ->
      with {:ok, input, entry} <-
             Vxpipe.Console.MCPListedOAuth.saved(
               options,
               tenant,
               Map.drop(input, ~w(listing endpoint_choice)),
               origin,
               entry
             ),
           do: prepare_protocol(options, input, origin, entry)
    end)
  end

  @impl true
  def prepare_reconnect(options, tenant, input, origin, registration) do
    prepare(Keyword.put(options, :registration, registration), tenant, input, origin)
  end

  def prepare(options, tenant, input, origin) do
    run(options, tenant, fn ->
      with {:ok, input, entry} <-
             Vxpipe.Console.MCPListedOAuth.input(options, tenant, input, origin),
           do: prepare_protocol(options, input, origin, entry)
    end)
  end

  @impl true
  def prepare_saved(options, tenant, input, origin, registration, entry) do
    options = Keyword.put(options, :registration, registration)

    run(options, tenant, fn ->
      with {:ok, input, entry} <-
             Vxpipe.Console.MCPListedOAuth.saved(options, tenant, input, origin, entry),
           do: prepare_protocol(options, input, origin, entry)
    end)
  end

  defp run(options, tenant, operation) do
    runner = Keyword.get(options, :preflight_runner, Vxpipe.MCP.PreflightRunner)
    Vxpipe.MCP.PreflightRunner.run(runner, tenant, operation)
  catch
    :exit, _ -> {:error, :oauth_preparation_failed}
  end

  defp prepare_protocol(options, input, origin, entry) do
    with {:ok, prepared} <- Vxpipe.MCP.OAuthPreparation.prepare(input, origin, options) do
      authorization = prepared.authorization

      {:ok,
       %Vxpipe.Calls.PreparedMCPOAuth{
         authorization_url: authorization.authorization_url,
         attributes: %{
           state: authorization.state,
           issuer: authorization.issuer,
           redirect_uri: authorization.redirect_uri,
           resource: authorization.resource,
           draft_revision: prepared.draft_revision
         },
         secrets:
           %{
             "code_verifier" => authorization.code_verifier,
             "registration_method" => input["auth_method"],
             "redirect_uri" => authorization.redirect_uri,
             "client_id" => prepared.client.client_id,
             "client_secret" => prepared.client.client_secret,
             "client_secret_expires_at" => prepared.client.client_secret_expires_at,
             "auth_method" => Atom.to_string(prepared.client.auth_method),
             "token_endpoint" => prepared.token_endpoint,
             "scopes" => authorization.scopes,
             "issuer_response_required" => prepared.issuer_response_required
           }
           |> Map.merge(prepared.extra_secrets || %{})
           |> listing(entry)
       }}
    end
  end

  defp listing(secrets, nil), do: secrets
  defp listing(secrets, entry), do: Map.put(secrets, "directory_entry", entry)
end
