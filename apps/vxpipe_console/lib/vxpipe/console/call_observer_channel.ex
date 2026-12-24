defmodule Vxpipe.Console.CallObserverChannel do
  @moduledoc "Signals committed inspection changes. Timeline content stays on the authorized HTTP routes."
  use Phoenix.Channel
  alias Vxpipe.Persistence.CallChanges

  @impl true
  def join("inspection:" <> scope, _, socket) do
    changes = Application.get_env(:vxpipe_console, :call_changes, CallChanges)

    with [tenant, call] <- String.split(scope, ":", parts: 2),
         true <- Regex.match?(~r/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/, call),
         :ok <- authorize(socket, tenant, call),
         {:ok, pid, ref} <- changes.subscribe(tenant, call) do
      Process.send_after(self(), :revalidate, 30_000)

      {:ok,
       assign(socket,
         tenant: tenant,
         call: call,
         listener: pid,
         subscription: ref,
         monitor: Process.monitor(pid),
         pending: false
       )}
    else
      _ -> {:error, %{reason: "unavailable"}}
    end
  end

  @impl true
  def handle_info(
        {:notification, pid, ref, _, ""},
        %{assigns: %{listener: pid, subscription: ref, pending: false}} = socket
      ) do
    Process.send_after(self(), :refresh, 75)
    {:noreply, assign(socket, :pending, true)}
  end

  def handle_info(event, socket) when event in [:refresh, :revalidate] do
    case authorize(socket, socket.assigns.tenant, socket.assigns.call) do
      :ok ->
        # LISTEN has no backlog. Also reconcile idle subscriptions after a silent DB reconnect.
        if event == :revalidate, do: Process.send_after(self(), :revalidate, 30_000)
        push(socket, "changed", %{})
        {:noreply, assign(socket, :pending, event == :revalidate and socket.assigns.pending)}

      {:error, reason}
      when reason in [
             :revoked,
             :expired,
             :disabled,
             :not_found,
             :invalid_session,
             :tenant_not_found,
             :call_not_found,
             :forbidden
           ] ->
        close(socket, "revoked")

      _ ->
        close(socket, "interrupted")
    end
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{assigns: %{monitor: ref}} = socket),
    do: close(socket, "interrupted")

  def handle_info(_, socket), do: {:noreply, socket}

  @impl true
  def handle_in(_, _, socket), do: {:noreply, socket}

  defp close(socket, event) do
    push(socket, event, %{})
    {:stop, :normal, socket}
  end

  defp authorize(socket, tenant, call) do
    with {:ok, principal} <- socket.assigns.authenticate.(),
         {:ok, _} <- Vxpipe.Calls.fetch_operator_call(principal, tenant, call) do
      :ok
    end
  end
end
