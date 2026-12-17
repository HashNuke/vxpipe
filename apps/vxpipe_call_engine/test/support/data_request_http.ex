defmodule Vxpipe.CallEngine.TestDataRequestHTTP do
  @moduledoc false
  import ExUnit.Callbacks
  alias Vxpipe.CallEngine

  def configure do
    original = Application.fetch_env!(:vxpipe_call_engine, CallEngine.Application)
    owner = self()

    options = [
      resolver: fn "example.com" -> {:ok, [{93, 184, 216, 34}]} end,
      transport: fn _, _, _, _, body, _ ->
        send(owner, {:sent, self(), JSON.decode!(body)})

        receive do
          {:ack, status} -> {:ok, status}
        after
          4_000 -> {:error, :closed}
        end
      end
    ]

    settings =
      original
      |> Keyword.put(:data_request_source, {__MODULE__, owner})
      |> Keyword.put(:data_request_webhook, options)

    Application.put_env(:vxpipe_call_engine, CallEngine.Application, settings)
    on_exit(fn -> Application.put_env(:vxpipe_call_engine, CallEngine.Application, original) end)
  end

  def register(owner, attempt) do
    send(owner, {:registered, self(), attempt})

    receive do
      :registered -> {:ok, %{response_token: "fixture"}}
    after
      3_000 -> {:error, :unavailable}
    end
  end

  def check(_, _), do: :ok
  def sign(_, _, id, _, _), do: {:ok, [{"webhook-id", id}]}
end
