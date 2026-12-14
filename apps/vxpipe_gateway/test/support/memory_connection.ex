defmodule Vxpipe.Gateway.MemoryConnection do
  @moduledoc false

  @behaviour Vxpipe.CallEngine.Telephony.Adapter
  alias Vxpipe.CallEngine.Telephony.Submission
  alias Vxpipe.Gateway.Telephony.ConfiguredServiceProfile

  @impl true
  def dial(options, request) do
    if options[:hold] do
      send(options[:observer], {:pending_direct, self()})

      receive do
        :accept_direct -> :ok
      after
        5_000 -> raise "direct dial was never released"
      end
    end

    send(Keyword.fetch!(options, :observer), {:memory_dial, request})

    {:ok,
     %Submission{
       status: :accepted,
       owner: options[:observer],
       remote_attempt_id: "outbound-attempt",
       provider_call_control_id: nil
     }}
  end

  @impl true
  def answer(options, request), do: accepted(request, options[:observer])

  @impl true
  def end_leg(_, request), do: accepted(request, nil)

  defp accepted(request, owner),
    do:
      {:ok,
       %Submission{
         status: :accepted,
         owner: owner,
         provider_call_control_id: request.leg.provider_call_control_id
       }}

  defp observer("observer:" <> encoded),
    do: encoded |> String.to_charlist() |> :erlang.list_to_pid()

  defp observer("hold:" <> encoded), do: observer("observer:" <> encoded)
  defp observer(_), do: self()

  def input_format, do: %{codec: :opus, sample_rate: 16_000, channels: 1}

  def media_pipelines do
    {:ok, pipelines} = Vxpipe.Gateway.Telephony.MediaPipelineSet.resolve(:telnyx)
    {:ok, %{pipelines | direct_output: Vxpipe.Gateway.MemoryOutput}}
  end

  def new(options) do
    {:ok,
     %ConfiguredServiceProfile{
       provider: :telnyx,
       provider_connection_id: Keyword.fetch!(options, :provider_connection_id),
       adapter: __MODULE__,
       adapter_options: [
         observer: observer(options[:api_key]),
         hold: match?("hold:" <> _, options[:api_key])
       ],
       verifier_options: []
     }}
  end
end
