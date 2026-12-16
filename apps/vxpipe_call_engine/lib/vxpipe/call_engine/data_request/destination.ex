defmodule Vxpipe.CallEngine.DataRequest.Destination do
  @moduledoc "Checks current tenant policy without holding the variable writer during I/O."

  @supervisor Vxpipe.CallEngine.DataRequest.PolicySupervisor

  def child_spec, do: {Task.Supervisor, name: @supervisor, max_children: 32}

  def source(options) do
    Keyword.get_lazy(options, :data_request_source, fn ->
      Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)[
        :data_request_source
      ]
    end)
  end

  def check({module, options}, requests, writer) when is_atom(module) do
    pins = Enum.map(requests, &elem(&1, 1)) |> Enum.uniq()

    task =
      Task.Supervisor.async_nolink(@supervisor, fn ->
        Enum.reduce_while(pins, :ok, fn pin, _ ->
          case module.check(options, pin) do
            :ok -> {:cont, :ok}
            {:error, :revoked} -> {:halt, {:revoked, pin.id}}
            _ -> {:halt, :unavailable}
          end
        end)
      end)

    case Task.yield(task, 750) || Task.shutdown(task, :brutal_kill) do
      {:ok, :ok} ->
        :ok

      {:ok, {:revoked, id}} ->
        GenServer.call(writer, {:disable_destination, id}, 1_000)
        :forbidden

      _ ->
        :forbidden
    end
  rescue
    _ -> :forbidden
  catch
    :exit, _ -> :forbidden
  end

  def check(_, _, _), do: :forbidden
end
