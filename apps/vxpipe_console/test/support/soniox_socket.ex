defmodule Vxpipe.Console.Test.SonioxSocket do
  @moduledoc false
  alias Vxpipe.Providers.Soniox.STTSocket

  def start_link(options) do
    endpoint = options |> Keyword.fetch!(:transport_options) |> Keyword.fetch!(:endpoint)
    connection = %{Keyword.fetch!(options, :connection) | url: endpoint}

    options
    |> Keyword.merge(connection: connection, transport_options: [])
    |> STTSocket.start_link()
  end

  defdelegate configure(socket, payload), to: STTSocket
  defdelegate send_audio(socket, audio), to: STTSocket
end
