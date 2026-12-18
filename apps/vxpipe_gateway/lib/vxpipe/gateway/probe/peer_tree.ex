defmodule Vxpipe.Gateway.Probe.PeerTree do
  @moduledoc false
  use Supervisor, restart: :temporary
  alias ExWebRTC.PeerConnection
  alias Vxpipe.Gateway.Probe.Peer

  def start_link(args), do: Supervisor.start_link(__MODULE__, args)

  @impl true
  def init({owner, session, role}) do
    children = [
      Supervisor.child_spec({PeerConnection, []}, restart: :temporary, significant: true),
      Supervisor.child_spec({Peer, {self(), owner, session, role}},
        restart: :temporary,
        significant: true
      )
    ]

    Supervisor.init(children, strategy: :one_for_all, auto_shutdown: :any_significant)
  end

  def child(tree, module) do
    {_, pid, _, _} = List.keyfind(Supervisor.which_children(tree), module, 0)
    pid
  end
end
