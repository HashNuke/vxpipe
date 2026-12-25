defmodule Vxpipe.Gateway.HTTP.FlowWrites do
  @moduledoc false
  import Plug.Conn
  alias Vxpipe.Calls.{FlowErrors, FlowRevision, ProviderAuth}
  alias Vxpipe.Gateway.HTTP.ProductAuthentication
  alias Vxpipe.Gateway.FlowJSON

  def init(options),
    do: %{
      enabled: Keyword.get(options, :enabled, false),
      browser_auth: Keyword.get(options, :browser_auth),
      backend: Keyword.get(options, :backend, {Vxpipe.Gateway.FlowAuthoring, []})
    }

  def route(conn, options, scope, tenant, segments) do
    case {conn.method, segments} do
      {"POST", []} ->
        handle(conn, options, scope, tenant, {:save, nil})

      {"PUT", [id]} ->
        handle(conn, options, scope, tenant, {:save, id})

      {"POST", [id, "revisions", version, "publish"]} ->
        handle(conn, options, scope, tenant, {:publish, id, version})

      _unmatched ->
        send_resp(conn, 404, "not found")
    end
  end

  def handle(conn, %{enabled: false}, _scope, _tenant, _operation),
    do: send_resp(conn, 404, "not found")

  def handle(conn, options, scope, tenant, operation) do
    case authenticate(conn, options, scope, tenant) do
      {:ok, conn, author} -> perform(conn, options, author, tenant, operation)
      {:halt, conn} -> conn
      {:error, reason} -> error(conn, reason)
      _invalid_result -> error(conn, :authoring_unavailable)
    end
  end

  defp perform(conn, options, author, tenant, operation) do
    with :ok <- ProviderAuth.tenant_key(tenant),
         {:ok, function, arguments, status} <- input(operation, conn.body_params),
         {:ok, %FlowRevision{tenant_key: ^tenant} = revision} <-
           backend(options, function, [author, tenant | arguments]) do
      json(conn, status, %{flow: FlowJSON.write_revision(revision)})
    else
      {:error, reason} -> error(conn, reason)
      _invalid_result -> error(conn, :authoring_unavailable)
    end
  end

  defp authenticate(conn, options, scope, tenant) do
    ProductAuthentication.authenticate(conn, options.browser_auth, fn secret ->
      backend(options, :authenticate, [scope, tenant, secret])
    end)
  end

  defp input({:save, nil}, %{"flow_definition" => flow_definition} = body) do
    if valid_create_body?(body) do
      {:ok, :save,
       [
         flow_definition,
         nil,
         Map.get(body, "participant_renames", %{}),
         nil,
         Map.get(body, "prompt_mentions_version")
       ], 201}
    else
      {:error, :invalid_request}
    end
  end

  defp input({:save, id}, %{"flow_definition" => flow_definition} = body)
       when is_binary(id) do
    if valid_id?(id) and valid_update_body?(body) do
      {:ok, :save,
       [
         flow_definition,
         id,
         Map.get(body, "participant_renames", %{}),
         Map.get(body, "base_revision"),
         Map.get(body, "prompt_mentions_version")
       ], 201}
    else
      {:error, :invalid_request}
    end
  end

  defp input({:publish, id, version}, body) when is_map(body) and map_size(body) == 0 do
    with true <- valid_id?(id),
         {revision, ""} when revision > 0 and revision <= 2_147_483_647 <- Integer.parse(version) do
      {:ok, :publish, [id, revision], 200}
    else
      _invalid -> {:error, :invalid_request}
    end
  end

  defp input(_operation, _body), do: {:error, :invalid_request}

  @doc false
  def definition_allowed?(object?, extra_keys?), do: object? and not extra_keys?

  defp valid_create_body?(%{"flow_definition" => flow_definition} = body) do
    keys = Map.keys(body) -- ["flow_definition", "participant_renames", "prompt_mentions_version"]

    definition_allowed?(is_map(flow_definition), keys != []) and
      (not is_map_key(body, "participant_renames") or
         valid_renames_input?(body["participant_renames"])) and
      (not is_map_key(body, "prompt_mentions_version") or
         valid_mentions_version?(body["prompt_mentions_version"]))
  end

  defp valid_create_body?(_body), do: false

  defp valid_update_body?(%{"flow_definition" => flow_definition} = body) do
    keys =
      Map.keys(body) --
        ["flow_definition", "participant_renames", "base_revision", "prompt_mentions_version"]

    definition_allowed?(is_map(flow_definition), keys != []) and
      (not is_map_key(body, "participant_renames") or
         valid_renames_input?(body["participant_renames"])) and
      (not is_map_key(body, "base_revision") or valid_base_revision?(body["base_revision"])) and
      (not is_map_key(body, "prompt_mentions_version") or
         valid_mentions_version?(body["prompt_mentions_version"]))
  end

  defp valid_update_body?(_body), do: false

  defp valid_renames_input?(renames) when is_map(renames) do
    MapSet.size(MapSet.new(Map.values(renames))) == map_size(renames) and
      Enum.all?(renames, fn {old, new} -> identifier?(old) and identifier?(new) end)
  end

  defp valid_renames_input?(_renames), do: false

  defp valid_base_revision?(value),
    do: is_integer(value) and value > 0 and value <= 2_147_483_647

  # The modern browser editor advertises typed prompt-mention support with
  # version 1. Older browsers send no signal; unknown versions fail closed.
  defp valid_mentions_version?(1), do: true
  defp valid_mentions_version?(_version), do: false

  defp identifier?(value),
    do:
      is_binary(value) and byte_size(value) in 1..128 and String.valid?(value) and
        Regex.match?(~r/\A[A-Za-z0-9_-]+\z/, value)

  defp valid_id?(id),
    do:
      is_binary(id) and byte_size(id) in 1..128 and String.valid?(id) and
        not String.contains?(id, [<<0>>, "\n", "\r"])

  defp backend(options, function, arguments) do
    {module, context} = options.backend
    apply(module, function, [context | arguments])
  rescue
    _error -> {:error, :authoring_unavailable}
  catch
    :exit, _reason -> {:error, :authoring_unavailable}
  end

  defp error(conn, reason) do
    {status, error} = FlowErrors.response(reason)
    json(conn, status, %{error: error})
  end

  defp json(conn, status, body) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("application/json")
    |> send_resp(status, JSON.encode!(body))
  end
end
