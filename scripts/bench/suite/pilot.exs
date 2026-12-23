# Only load named, offline suites. Counters are VM-wide, so each invocation owns a VM.
Code.append_path(
  Path.wildcard(Path.join(to_string(:code.root_dir()), "lib/tools-*/ebin"))
  |> hd()
)

Code.require_file("test/test_helper.exs")
ExUnit.configure(seed: 0, max_cases: 1)

defmodule Vxpipe.CoveragePilot do
  def scope("vxpipe_gateway") do
    {"test/vxpipe/gateway/telephony/outgoing_leg_test.exs",
     [
       Vxpipe.Gateway.Telephony.OutgoingLeg,
       Vxpipe.Gateway.Telephony.OutgoingLegConnector,
       Vxpipe.Gateway.Telephony.OutgoingLegDialer,
       Vxpipe.Gateway.Telephony.OutgoingLegIdentity,
       Vxpipe.Gateway.Telephony.OutgoingLegLifecycle,
       Vxpipe.Gateway.Telephony.StaffRing
     ]}
  end

  def scope("vxpipe_call_engine") do
    {"test/vxpipe/call_engine/agent_runtime/idle_room_test.exs",
     [
       Vxpipe.CallEngine.RoomAuthority.IdleWait,
       Vxpipe.CallEngine.Tool.Idle,
       Vxpipe.CallEngine.Tool.Idle.Request,
       Vxpipe.CallEngine.RoomAuthority.TurnState
     ]}
  end

  def collect(name, line) do
    {_, modules} = scope(Path.basename(File.cwd!()))
    Enum.each(modules, &:code.reset_coverage/1)
    start = System.monotonic_time(:microsecond)

    ExUnit.Callbacks.on_exit(fn ->
      us = System.monotonic_time(:microsecond) - start

      hits =
        for m <- modules, {l, n} <- :code.get_coverage(:line, m), n > 0, do: "#{inspect(m)}:#{l}"

      emit(%{name: name, line: line, hits: Enum.sort(hits), us: us})
    end)
  end

  def emit(row),
    do: File.write!(System.fetch_env!("VXPIPE_PILOT"), [JSON.encode!(row), "\n"], [:append])

  def run do
    {path, modules} = scope(Path.basename(File.cwd!()))
    for m <- modules, do: {:ok, ^m} = :cover.compile_beam(m)

    # Keep source locations and parameter expansion. Register before fixture
    # callbacks so their cleanup runs before the final coverage snapshot.
    {ast, 1} =
      Macro.prewalk(Code.string_to_quoted!(File.read!(path)), 0, fn
        {:setup, meta, [[do: body]]}, n ->
          hook =
            quote do
              Vxpipe.CoveragePilot.collect(var!(context).test, var!(context).line)
              unquote(body)
            end

          {{:setup, meta, [{:context, meta, nil}, [do: hook]]}, n + 1}

        node, n ->
          {node, n}
      end)

    [{mod, _}] = Code.compile_quoted(ast, Path.expand(path))
    expected = Enum.map(mod.__ex_unit__().tests, &Atom.to_string(&1.name))
    emit(%{path: path, modules: Enum.map(modules, &inspect/1), expected: expected})
    ExUnit.after_suite(fn stats -> emit(%{stats: stats}) end)
  end
end

Vxpipe.CoveragePilot.run()
