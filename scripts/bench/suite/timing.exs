defmodule Vxpipe.TestTiming do
  use GenServer

  def init(options) do
    {:ok, file} = File.open(System.fetch_env!("VXPIPE_TIMINGS"), [:append])

    emit(file, %{
      kind: "start",
      app: Path.basename(File.cwd!()),
      seed: options[:seed],
      max_cases: options[:max_cases],
      exclude: inspect(options[:exclude])
    })

    {:ok, {file, 0}}
  end

  def handle_cast({:test_finished, test}, {file, count}) do
    outcome =
      case test.state do
        nil -> "passed"
        {reason, _} -> Atom.to_string(reason)
      end

    emit(file, %{
      kind: "test",
      module: inspect(test.module),
      name: Atom.to_string(test.name),
      path: Path.relative_to_cwd(test.tags.file),
      line: test.tags.line,
      async: test.module.__ex_unit__(:config).async?,
      outcome: outcome,
      us: test.time
    })

    {:noreply, {file, count + 1}}
  end

  def handle_cast({:suite_finished, times}, {file, count} = state) do
    emit(file, %{kind: "finish", count: count, times: times})
    File.close(file)
    {:noreply, state}
  end

  def handle_cast(_, state), do: {:noreply, state}

  defp emit(file, row), do: :ok = IO.binwrite(file, [JSON.encode_to_iodata!(row), "\n"])
end
