defmodule Vxpipe.Console.Test.AssemblyAISocket do
  @moduledoc false
  alias Vxpipe.Providers.AssemblyAI.STTSocket

  def start_link(options) do
    endpoint = options |> Keyword.fetch!(:transport_options) |> Keyword.fetch!(:endpoint)
    connection = %{Keyword.fetch!(options, :connection) | url: endpoint}

    options
    |> Keyword.merge(connection: connection, transport_options: [])
    |> STTSocket.start_link()
  end

  defdelegate finish_input(socket), to: STTSocket
  defdelegate force_endpoint(socket), to: STTSocket
  defdelegate send_audio(socket, audio), to: STTSocket
end
