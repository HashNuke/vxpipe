defmodule Vxpipe.Gateway.MCP.ToolArguments do
  @moduledoc false

  # Tool schemas are a fixed application catalog. Build the validators once
  # so authorization before dispatch costs one validation per request.
  def validate(arguments, schema) when is_map(arguments) do
    {validator, defaults} = compiled(schema)
    normalized = Map.merge(defaults, stringify_keys(arguments))

    with :ok <- reject_float_integers(normalized, schema),
         {:ok, _validated} <- JSV.validate(normalized, validator, cast: false) do
      {:ok, normalized}
    else
      {:error, _invalid} -> {:error, :invalid_tool_arguments}
    end
  end

  def validate(_, _), do: {:error, :invalid_tool_arguments}

  # Historic ExMCP helper stringified keys before validation so Elixir callers
  # may pass atom keys. JSV raises on atom keys, so normalize first and return
  # string-keyed arguments for the string-keyed downstream call sites.
  defp stringify_keys(map) when is_map(map) do
    for {key, value} <- map, into: %{} do
      {to_string(key), stringify_keys(value)}
    end
  end

  defp stringify_keys(list) when is_list(list), do: Enum.map(list, &stringify_keys/1)
  defp stringify_keys(other), do: other

  # JSON Schema treats 1.0 as an integer and JSV truncates it, but the historic
  # helper rejected floats for integer schemas. Reject them before dispatch.
  defp reject_float_integers(data, schema) when is_map(schema) do
    with :ok <- reject_float_for_type(data, schema_type(schema)),
         :ok <- reject_nested(data, schema) do
      :ok
    end
  end

  defp reject_float_integers(_data, _schema), do: :ok

  defp reject_float_for_type(data, types) when is_float(data) do
    if "integer" in types and "number" not in types do
      {:error, :invalid_tool_arguments}
    else
      :ok
    end
  end

  defp reject_float_for_type(_data, _types), do: :ok

  defp reject_nested(data, schema) when is_map(data) do
    case schema_properties(schema) do
      nil -> :ok
      properties when map_size(properties) == 0 -> :ok
      properties -> reject_properties(data, properties)
    end
  end

  defp reject_nested(data, schema) when is_list(data) do
    case schema_items(schema) do
      nil -> :ok
      item_schema -> reject_items(data, item_schema)
    end
  end

  defp reject_nested(_data, _schema), do: :ok

  defp reject_properties(data, properties) do
    stringified =
      for {key, subschema} <- properties, into: %{} do
        {to_string(key), subschema}
      end

    Enum.reduce_while(data, :ok, fn {key, value}, :ok ->
      case Map.fetch(stringified, key) do
        {:ok, subschema} ->
          case reject_float_integers(value, subschema) do
            :ok -> {:cont, :ok}
            error -> {:halt, error}
          end

        :error ->
          {:cont, :ok}
      end
    end)
  end

  defp reject_items(data, item_schema) do
    Enum.reduce_while(data, :ok, fn value, :ok ->
      case reject_float_integers(value, item_schema) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp schema_type(schema) do
    (schema[:type] || schema["type"] || [])
    |> List.wrap()
    |> Enum.map(&to_string/1)
  end

  defp schema_properties(schema) do
    case Map.fetch(schema, :properties) do
      {:ok, properties} -> properties
      :error -> Map.get(schema, "properties")
    end
  end

  defp schema_items(schema) do
    case Map.fetch(schema, :items) do
      {:ok, items} -> items
      :error -> Map.get(schema, "items")
    end
  end

  defp compiled(schema) do
    key = {__MODULE__, schema}

    case :persistent_term.get(key, nil) do
      nil ->
        defaults =
          for {name, %{default: value}} <- schema.properties,
              into: %{},
              do: {to_string(name), value}

        value = {JSV.build!(schema, atoms: false, resolver: []), defaults}
        :persistent_term.put(key, value)
        value

      value ->
        value
    end
  end
end
