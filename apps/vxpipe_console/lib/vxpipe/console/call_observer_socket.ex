defmodule Vxpipe.Console.CallObserverSocket do
  @moduledoc false
  use Phoenix.Socket
  alias Vxpipe.Console.{TelephonyHostGuard, UserIdentity, UserSession}

  channel "inspection:*", Vxpipe.Console.CallObserverChannel

  @impl true
  def connect(_, socket, %{uri: %URI{host: host}, session: session} = info)
      when is_binary(host) and is_map(session) do
    # Keep the cookie out of assigns and resolve current authority on every use.
    authenticate = fn ->
      backend = Application.get_env(:vxpipe_console, :user_identity_backend, UserIdentity)
      UserSession.fetch_session(session, backend: backend)
    end

    with true <- Vxpipe.Console.OperatorTraffic.secure_socket?(info),
         false <- TelephonyHostGuard.public_host?(host),
         {:ok, _} <- authenticate.() do
      {:ok, assign(socket, :authenticate, authenticate)}
    else
      _ -> :error
    end
  end

  def connect(_, _, _), do: :error

  @impl true
  def id(_), do: nil
end
