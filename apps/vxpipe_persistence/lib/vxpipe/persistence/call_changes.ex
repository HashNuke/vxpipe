defmodule Vxpipe.Persistence.CallChanges do
  @moduledoc """
  One PostgreSQL LISTEN connection per node. The subscribing process owns its
  registration and must re-read authorized history after joining or reconnecting.
  """
  alias Vxpipe.Persistence.Repo

  def child_spec(_), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [[]]}}

  def start_link(_) do
    Repo.config()
    |> Keyword.merge(name: __MODULE__, sync_connect: false, auto_reconnect: true)
    |> Postgrex.Notifications.start_link()
  end

  def subscribe(tenant, call) do
    with true <- is_binary(tenant) and byte_size(tenant) == 16,
         {:ok, id} <- Ecto.UUID.cast(call),
         pid when is_pid(pid) <- Process.whereis(__MODULE__),
         {:ok, ref} <- Postgrex.Notifications.listen(pid, "vxc_#{tenant}_#{id}", timeout: 2_000) do
      {:ok, pid, ref}
    else
      _ -> {:error, :unavailable}
    end
  catch
    :exit, _ -> {:error, :unavailable}
  end
end
