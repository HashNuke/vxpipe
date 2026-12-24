defmodule Vxpipe.TestDeclarations do
  @checks ~w(assert refute assert_receive refute_receive assert_received refute_received assert_raise assert_in_delta refute_in_delta)a

  def scan(path) do
    ast = Code.string_to_quoted!(File.read!(path), file: path)
    walk(ast, path, "", [])
  end

  defp walk({:__block__, _, statements}, path, params, _) do
    Enum.reduce(statements, [], fn
      {:@, _, [{:tag, _, _}]} = tag, tags ->
        [fingerprint(tag) | tags]

      node, tags ->
        walk(node, path, params, tags)
        []
    end)
  end

  defp walk({:test, meta, [name | rest]}, path, params, tags) when rest != [] do
    body = List.last(rest)

    checks =
      for {op, _, args} = node <- Macro.prewalker(body),
          op in @checks,
          is_list(args),
          do: fingerprint(node)

    row = %{
      path: path,
      line: meta[:line],
      title: Macro.to_string(name),
      parameters: params,
      tags: tags,
      checks: checks,
      body: fingerprint(body)
    }

    IO.puts(JSON.encode!(row))
  end

  defp walk({:for, _, args}, path, params, tags) do
    {opts, generators} = List.pop_at(args, -1)

    if is_list(opts) do
      domain = Enum.map_join(generators, ", ", &Macro.to_string/1)
      walk(opts[:do], path, params <> domain, tags)
    end
  end

  defp walk({_, _, args}, path, params, tags) when is_list(args),
    do: walk(args, path, params, tags)

  defp walk({_, body}, path, params, tags), do: walk(body, path, params, tags)

  defp walk(nodes, path, params, tags) when is_list(nodes),
    do: Enum.each(nodes, &walk(&1, path, params, tags))

  defp walk(_, _, _, _), do: :ok

  defp fingerprint(node), do: Base.encode16(:crypto.hash(:sha256, Macro.to_string(node)))
end

paths =
  case System.argv() do
    [] -> Path.wildcard("apps/*/test/**/*_test.exs")
    selected -> selected
  end

Enum.each(paths, &Vxpipe.TestDeclarations.scan/1)
