# Run from the umbrella root. Read private receiver configuration from standard input.
alias Vxpipe.Examples.DataRequestReceiver

unless Code.ensure_loaded?(DataRequestReceiver),
  do: Code.require_file("lib/data_request_receiver.ex", __DIR__)

{:ok, _} = Application.ensure_all_started(:bandit)
{:ok, _} = Application.ensure_all_started(:req)

case IO.read(:stdio, :eof) |> JSON.decode() do
  {:ok,
   %{
     "tenant" => tenant,
     "endpoint_id" => endpoint_id,
     "public_keys" => keys,
     "callback_token" => token,
     "origin" => origin
   } =
       config}
  when is_binary(tenant) and is_binary(endpoint_id) and is_binary(token) and is_binary(origin) and
         is_list(keys) and
         length(keys) in 1..2 ->
    options =
      DataRequestReceiver.init(
        tenant: tenant,
        endpoint_id: endpoint_id,
        public_keys: keys,
        callback_token: token,
        origin: origin,
        seen: DataRequestReceiver.Seen
      )

    port = Map.get(config, "port", 4100)

    children = [
      %{
        id: DataRequestReceiver.Seen,
        start: {Agent, :start_link, [fn -> %{} end, [name: DataRequestReceiver.Seen]]}
      },
      {Bandit,
       plug: {DataRequestReceiver, options}, ip: {127, 0, 0, 1}, port: port, startup_log: false}
    ]

    {:ok, supervisor} =
      Supervisor.start_link(children,
        strategy: :rest_for_one,
        name: DataRequestReceiver.Supervisor
      )

    ref = Process.monitor(supervisor)
    IO.puts("Synthetic receiver listening on http://127.0.0.1:#{port}/crm")

    receive do
      {:DOWN, ^ref, :process, ^supervisor, _} -> System.halt(1)
    end

  _ ->
    IO.puts(:stderr, "Expected private receiver configuration on standard input")
    System.halt(1)
end
