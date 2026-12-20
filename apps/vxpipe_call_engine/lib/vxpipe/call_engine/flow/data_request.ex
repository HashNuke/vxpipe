defmodule Vxpipe.CallEngine.Flow.DataRequest do
  @moduledoc """
  Flow-owned settings for a data request. A parsed URL is not delivery authority.
  Preparation must separately resolve the tenant's approved destination.
  """
  alias Vxpipe.CallEngine.Flow.VariableSchema
  alias Vxpipe.CallEngine.FlowValidation, as: Validation

  @code :invalid_flow
  @message "The flow is invalid."
  @enforce_keys [:url, :timeout_seconds, :retry_limit, :success_field]
  @derive {Inspect, except: [:url]}
  @policy [
    retry_mode: :agent,
    export_approved: true,
    evidence_sections: [],
    protected_tools: [],
    protected_transfers: []
  ]
  defstruct @enforce_keys ++ @policy

  @type t :: %__MODULE__{
          export_approved: boolean(),
          evidence_sections: [String.t()],
          protected_tools: [String.t()],
          protected_transfers: [String.t()],
          url: String.t(),
          timeout_seconds: pos_integer(),
          retry_limit: non_neg_integer(),
          retry_mode: :agent | :automatic,
          success_field: %{section: String.t(), variable: String.t()}
        }

  def settings("data_request", :platform, "data_request", input, path) do
    path = path ++ ["settings"]

    with {:ok, config} <-
           Validation.normalize_map(
             input[:settings],
             @enforce_keys ++ Keyword.keys(@policy),
             @code,
             @message,
             path
           ),
         {:ok, policy} <- policy(config, path),
         :ok <- validate_url(config[:url], path),
         {:ok, timeout} <-
           Validation.positive_integer(
             Map.get(config, :timeout_seconds, 120),
             @code,
             @message,
             path ++ ["timeout_seconds"]
           ),
         :ok <- validate_expiry(timeout, path),
         {:ok, retries} <- retry_limit(Map.get(config, :retry_limit, 1), path),
         {:ok, mode} <- retry_mode(Map.get(config, :retry_mode, "agent"), path),
         {:ok, field} <- success_field(config[:success_field], path ++ ["success_field"]) do
      {:ok,
       %__MODULE__{
         export_approved: policy.export_approved,
         evidence_sections: policy.evidence_sections,
         protected_tools: policy.protected_tools,
         protected_transfers: policy.protected_transfers,
         url: config.url,
         timeout_seconds: timeout,
         retry_limit: retries,
         retry_mode: mode,
         success_field: field
       }}
    end
  end

  def settings(_, :platform, "data_request", _, path),
    do: invalid(path, "must be registered as data_request")

  def settings(_, _, _, %{settings: _}, path),
    do: invalid(path ++ ["settings"], "is only supported for data_request")

  def settings(_, _, _, _, _), do: {:ok, nil}

  defp policy(config, path) do
    values = Map.merge(Map.new(@policy), config)

    if is_boolean(values.export_approved) and
         Enum.all?(
           [values.evidence_sections, values.protected_tools, values.protected_transfers],
           &valid_names?/1
         ), do: {:ok, values}, else: invalid(path, "invalid export approval or protection policy")
  end

  defp valid_names?(names) when is_list(names),
    do: Enum.uniq(names) == names and Enum.all?(names, &is_binary/1)

  defp valid_names?(_), do: false

  defp validate_url(url, path) do
    with {:ok, value} <- Validation.string(url, @code, @message, path ++ ["url"], maximum: 2048),
         {:ok, %URI{scheme: "https", host: host, userinfo: nil, fragment: nil, port: port}}
         when host not in [nil, ""] and port in 1..65535 <- URI.new(value) do
      :ok
    else
      _ ->
        invalid(path ++ ["url"], "choose an HTTPS destination without credentials or fragments")
    end
  end

  # The webhook and the persistent route must both carry a UTC expiry.
  defp validate_expiry(timeout, path) do
    if timeout <= DateTime.diff(~U[9999-12-31 23:59:59Z], DateTime.utc_now(), :second),
      do: :ok,
      else: invalid(path ++ ["timeout_seconds"], "must have a representable expiry")
  end

  defp retry_limit(value, _) when is_integer(value) and value >= 0, do: {:ok, value}
  defp retry_limit(_, path), do: invalid(path ++ ["retry_limit"], "must be a nonnegative integer")

  # Existing definitions may ask for permission or hand off after a timeout.
  # A retry limit alone has never authorized sending another request.
  defp retry_mode(value, _) when value in ["agent", :agent], do: {:ok, :agent}
  defp retry_mode(value, _) when value in ["automatic", :automatic], do: {:ok, :automatic}
  defp retry_mode(_, path), do: invalid(path ++ ["retry_mode"], "choose agent or automatic")

  defp success_field(field, path) do
    with {:ok, input} <-
           Validation.normalize_map(field, [:section, :variable], @code, @message, path),
         {:ok, section} <-
           Validation.identifier(input[:section], @code, @message, path ++ ["section"]),
         {:ok, variable} <-
           Validation.string(input[:variable], @code, @message, path ++ ["variable"]) do
      {:ok, %{section: section, variable: variable}}
    end
  end

  def validate(participants, sections) do
    bindings =
      for {key, owner} <- participants,
          {_, %{settings: %__MODULE__{} = settings}} <- owner.tools,
          do: {key, owner, settings.success_field}

    writers =
      for {_, participant} <- participants,
          {section, :read_write} <- participant.variable_permissions.grants,
          into: MapSet.new(),
          do: section

    counts = Enum.frequencies_by(bindings, &elem(&1, 2))

    Enum.reduce_while(bindings, :ok, fn {key, owner, field}, :ok ->
      path = ["participants", key, "tools", "data_request", "settings", "success_field"]
      access = Map.get(owner.variable_permissions.grants, field.section)

      settings = owner.tools["data_request"].settings

      cond do
        not valid_references?(owner, settings) or
            not consistent_tools?(participants, owner, settings) ->
          {:halt,
           invalid(
             Enum.drop(path, -1),
             "check evidence sections, protected tools and transfer destinations"
           )}

        not exclusive_read?(access, MapSet.member?(writers, field.section)) ->
          {:halt,
           invalid(path, "choose a section this agent can read and no participant can write")}

        Map.fetch!(counts, field) > 1 ->
          {:halt, invalid(path, "must belong to a single data request")}

        not boolean_field?(Map.get(sections, field.section), field.variable) ->
          {:halt, invalid(path, "choose a nullable boolean field")}

        true ->
          {:cont, :ok}
      end
    end)
  end

  # Local aliases must not remove or add authority when the active participant changes.
  defp consistent_tools?(participants, owner, settings) do
    Enum.all?(settings.protected_tools, fn name ->
      expected = identity(Map.fetch!(owner.tools, name))

      expected != :invalid and
        Enum.all?(participants, fn {_, participant} ->
          Enum.all?(participant.tools, fn {key, tool} ->
            actual = identity(tool)
            actual != :invalid and key == name == (actual == expected)
          end)
        end)
    end)
  end

  defp identity(%{
         type: :mcp,
         remote: %{scope: scope, integration_id: integration, remote_name: name}
       })
       when is_binary(integration) and is_binary(name),
       do: {:mcp, scope, integration, name}

  defp identity(%{type: :mcp, remote: _}), do: :invalid

  defp identity(%{type: type, integration: integration, tool: tool}),
    do: {type, integration, tool}

  defp identity(%{type: type, action: action}), do: {type, action}
  defp identity(_), do: :other

  defp valid_references?(owner, settings) do
    Enum.all?(settings.evidence_sections, &Map.has_key?(owner.variable_permissions.grants, &1)) and
      Enum.all?(settings.protected_transfers, &(&1 in owner.transfers)) and
      Enum.all?(
        settings.protected_tools,
        &(&1 != "data_request" and Map.has_key?(owner.tools, &1))
      )
  end

  @doc false
  def exclusive_read?(:read, false), do: true
  def exclusive_read?(_, _), do: false

  defp boolean_field?(%{schema: schema}, variable) do
    case VariableSchema.property(VariableSchema.write_schema(schema), [variable]) do
      %{"type" => type} = node when type in [["boolean", "null"], ["null", "boolean"]] ->
        Enum.all?([nil, true, false], &(&1 in Map.get(node, "enum", [nil, true, false])))

      _ ->
        false
    end
  end

  defp boolean_field?(_, _), do: false
  defp invalid(path, reason), do: Validation.invalid(@code, @message, path, reason)
end
