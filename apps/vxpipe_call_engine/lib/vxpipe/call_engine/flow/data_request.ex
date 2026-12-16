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
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          url: String.t(),
          timeout_seconds: pos_integer(),
          retry_limit: non_neg_integer(),
          success_field: %{section: String.t(), variable: String.t()}
        }

  def settings("data_request", :platform, "data_request", input, path) do
    path = path ++ ["settings"]

    with {:ok, config} <-
           Validation.normalize_map(input[:settings], @enforce_keys, @code, @message, path),
         :ok <- validate_url(config[:url], path),
         {:ok, timeout} <-
           Validation.positive_integer(
             Map.get(config, :timeout_seconds, 120),
             @code,
             @message,
             path ++ ["timeout_seconds"]
           ),
         {:ok, retries} <- retry_limit(Map.get(config, :retry_limit, 1), path),
         {:ok, field} <- success_field(config[:success_field], path ++ ["success_field"]) do
      {:ok,
       %__MODULE__{
         url: config.url,
         timeout_seconds: timeout,
         retry_limit: retries,
         success_field: field
       }}
    end
  end

  def settings(_, :platform, "data_request", _, path),
    do: invalid(path, "must be registered as data_request")

  def settings(_, _, _, %{settings: _}, path),
    do: invalid(path ++ ["settings"], "is only supported for data_request")

  def settings(_, _, _, _, _), do: {:ok, nil}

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

  defp retry_limit(value, _) when is_integer(value) and value >= 0, do: {:ok, value}
  defp retry_limit(_, path), do: invalid(path ++ ["retry_limit"], "must be a nonnegative integer")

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

      cond do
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
