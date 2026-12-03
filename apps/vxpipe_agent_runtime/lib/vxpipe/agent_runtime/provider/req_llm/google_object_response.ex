defmodule Vxpipe.AgentRuntime.Provider.ReqLLM.GoogleObjectResponse do
  @moduledoc false

  # ReqLLM 1.31's buffered object decoder concatenates every text part,
  # including private thoughts. Its tool-call decoder handles thoughts natively.
  def options(options) do
    Keyword.update(options, :req_http_options, [plugins: [__MODULE__]], fn http ->
      Keyword.update(http, :plugins, [__MODULE__], &(&1 ++ [__MODULE__]))
    end)
  end

  def attach(request) do
    Req.Request.append_response_steps(request, google_object_privacy: &public_object/1)
  end

  defp public_object({request, %Req.Response{status: 200, body: body} = response}) do
    # Some endpoints return JSON without a JSON content type.
    body =
      case body do
        raw when is_binary(raw) ->
          case JSON.decode(raw) do
            {:ok, decoded} -> decoded
            _ -> raw
          end

        decoded ->
          decoded
      end

    {request, %{response | body: filter_thoughts(body)}}
  end

  defp public_object(pair), do: pair

  defp filter_thoughts(
         %{"candidates" => [%{"content" => %{"parts" => parts}} = first | rest]} = body
       )
       when is_list(parts) do
    if Enum.any?(parts, &match?(%{"functionCall" => %{}}, &1)) do
      body
    else
      public = Enum.reject(parts, &match?(%{"thought" => true}, &1))
      %{body | "candidates" => [put_in(first, ["content", "parts"], public) | rest]}
    end
  end

  defp filter_thoughts(body), do: body
end
