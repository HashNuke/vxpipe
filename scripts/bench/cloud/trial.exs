directory = Path.dirname(__ENV__.file)
Code.prepend_path(Path.join(directory, "support"))
Code.prepend_path(Path.join(directory, "ex_unit/ebin"))

mode =
  case System.fetch_env!("VXPIPE_BENCH_MODE") do
    "llm_tts" -> :llm_tts
    "sts_provider" -> :sts_provider
    "sts_duplex" -> :sts_duplex
  end

{:ok, _} = Application.ensure_all_started(:vxpipe_call_engine)
pool = Vxpipe.CallEngine.Speech.Silero.Pool.status()

IO.puts(
  "BENCH_VM " <>
    JSON.encode!(%{
      schedulers: System.schedulers_online(),
      dirty_cpu: :erlang.system_info(:dirty_cpu_schedulers_online),
      workers: pool.active_workers
    })
)

ExUnit.start(autorun: false, seed: 0, max_cases: 1, exclude: [:test], include: [mode: mode])
Code.require_file(Path.join(directory, "call_load_test.exs"))
%{failures: failures, total: total, excluded: excluded} = ExUnit.run()
System.halt(if failures == 0 and total - excluded == 1, do: 0, else: 1)
