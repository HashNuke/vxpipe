defmodule Vxpipe.CallEngine.ProcessNames do
  @moduledoc """
  Local process names. A bare name targets the current holder. Delayed work
  must use a generation-qualified key or validate its token at the recipient.
  """

  @callback register_name(term(), pid()) :: :yes | :no
  @callback unregister_name(term()) :: term()
  @callback whereis_name(term()) :: pid() | :undefined
  @callback send(term(), term()) :: term()
  @callback register(term(), term()) :: :ok | {:error, {:already_registered, pid()}}
  @callback unregister(term()) :: :ok
  @callback lookup(term()) :: {pid(), term()} | nil
  @callback update_value(term(), (term() -> term())) :: {term(), term()} | :error
  @callback unregister_match(term(), term()) :: :ok
  @callback child_spec(keyword()) :: Supervisor.child_spec()
  @callback select(binary(), binary(), binary()) :: [{term(), pid()}]

  def name(key), do: {:via, adapter(), key}
  def key({:via, _adapter, key}), do: key
  def whereis(key), do: GenServer.whereis(name(key))

  @doc "Registers the calling process under `key` with an attached value."
  def register(key, value), do: adapter().register(key, value)

  @doc "Removes the calling process's registration under `key`."
  def unregister(key), do: adapter().unregister(key)

  @doc "Returns the current holder of `key` and its value."
  def lookup(key), do: adapter().lookup(key)

  @doc "Returns `[{holder, value}]` for `key`, or `[]`."
  def entries(key) do
    case lookup(key) do
      nil -> []
      {pid, value} -> [{pid, value}]
    end
  end

  @doc "Updates the value the calling process registered under `key`."
  def update_value(key, fun), do: adapter().update_value(key, fun)

  @doc "Removes the calling process's registration under `key` when its value matches."
  def unregister_match(key, value), do: adapter().unregister_match(key, value)

  @doc "The naming backend, started once by the application."
  def child_spec(options), do: adapter().child_spec(options)

  def select_participant(tenant, room, participant)
      when is_binary(tenant) and is_binary(room) and is_binary(participant),
      do: adapter().select(tenant, room, participant)

  defp adapter do
    :vxpipe_call_engine
    |> Application.fetch_env!(:process_names)
    |> Keyword.fetch!(:adapter)
  end
end
