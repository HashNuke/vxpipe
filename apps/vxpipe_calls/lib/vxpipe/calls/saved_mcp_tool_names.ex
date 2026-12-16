defmodule Vxpipe.Calls.SavedMCPToolNames do
  @moduledoc false

  @uuid ~r/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i
  @limit 64

  def from_records(records) do
    records
    |> Enum.filter(&Regex.match?(@uuid, &1.id))
    |> Enum.flat_map(fn record ->
      server = component(Map.get(record, :server_name) || "mcp", "mcp")
      Enum.map(record.catalog, &{{record.id, &1["name"]}, qualified(server, &1["name"])})
    end)
    |> Enum.sort()
    |> Enum.map_reduce(MapSet.new(), fn {key, base}, occupied ->
      name = available(base, occupied)
      {{key, name}, MapSet.put(occupied, name)}
    end)
    |> elem(0)
    |> Map.new()
  end

  defp component(value, fallback) do
    case value |> String.replace(~r/[^a-zA-Z0-9_-]+|-{2,}/, "_") |> String.trim("-") do
      "" -> fallback
      name -> name
    end
  end

  defp qualified(server, tool) do
    server = if server =~ ~r/^[0-9]/, do: "mcp_" <> server, else: server
    tool = component(tool, "tool")
    server = String.slice(server, 0, max(16, @limit - 2 - byte_size(tool)))

    server <>
      "__" <>
      (tool |> String.slice(0, @limit - 2 - byte_size(server)) |> String.trim_trailing("-"))
  end

  defp available(base, occupied) do
    if MapSet.member?(occupied, base) do
      Enum.find_value(Stream.iterate(2, &(&1 + 1)), fn index ->
        suffix = "_#{index}"
        name = String.slice(base, 0, @limit - byte_size(suffix)) <> suffix
        unless MapSet.member?(occupied, name), do: name
      end)
    else
      base
    end
  end

  # Recognize the exact key the older editor generated, preserving intentional aliases.
  defp legacy_name(id, tool) do
    digest =
      :crypto.hash(:sha256, [id, 0, tool]) |> Base.encode16(case: :lower) |> binary_part(0, 12)

    prefix = tool |> String.replace(~r/[^a-zA-Z0-9_]+/, "_") |> String.slice(0, 47)
    "mcp_" <> prefix <> "_" <> digest
  end

  # Only the registration and its visibility override change. The prompt compiler
  # still validates each occurrence against the selection and bytes the author saved.
  def prepare_registration(flow, names) do
    {participants, {overrides, prompt_sources}} =
      Enum.map_reduce(flow.participants, {flow.tool_visibility.overrides, %{}}, fn
        {key, participant}, {overrides, sources} ->
          protected =
            case participant.tools["data_request"] do
              %{settings: %{protected_tools: keys}} -> keys
              _ -> []
            end

          aliases = Map.drop(renames(participant.tools, names), protected)

          tools =
            Map.new(participant.tools, fn {old, selection} ->
              name = Map.get(aliases, old, old)
              {name, %{selection | name: name}}
            end)

          overrides =
            Map.replace_lazy(overrides, key, fn levels ->
              Map.new(levels, fn {old, level} -> {Map.get(aliases, old, old), level} end)
            end)

          sources =
            if map_size(aliases) > 0 and
                 is_list(participant.prompt_mentions) and
                 Enum.any?(participant.prompt_mentions, &match?(%{kind: :tool}, &1)) do
              Map.put(sources, key, {participant, aliases})
            else
              sources
            end

          {{key, %{participant | tools: tools}}, {overrides, sources}}
      end)

    upgraded = %{
      flow
      | participants: Map.new(participants),
        tool_visibility: %{flow.tool_visibility | overrides: overrides}
    }

    {upgraded, prompt_sources}
  end

  defp renames(tools, names) do
    occupied = MapSet.new(Map.keys(tools))

    for {old, %{type: :mcp, integration: id, tool: tool}} <- Enum.sort(tools),
        base = names[{id, tool}],
        old == legacy_name(id, tool),
        reduce: {%{}, occupied} do
      {renames, used} ->
        name = available(base, used)
        {Map.put(renames, old, name), MapSet.put(used, name)}
    end
    |> elem(0)
  end
end
