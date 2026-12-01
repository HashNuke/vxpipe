defmodule Vxpipe.AgentRuntime.ModelCatalogRecord do
  @moduledoc "Validates and converts one normalized catalog record at ingestion and on cached reads."

  @modalities %{
    "text" => :text,
    "audio" => :audio,
    "image" => :image,
    "video" => :video,
    "pdf" => :pdf
  }

  def model(
        %{
          "id" => id,
          "name" => name,
          "limits" => limits,
          "modalities" => %{"input" => input, "output" => output},
          "tool_call" => tools,
          "reasoning" => reasoning
        },
        provider
      )
      when is_binary(id) and is_binary(name) and is_map(limits) and is_list(input) and
             is_list(output) and
             is_boolean(tools) and is_boolean(reasoning) do
    if Enum.all?(input ++ output, &is_binary/1) do
      ReqLLM.model(%{
        id: id,
        provider: provider,
        name: name,
        limits: %{context: limits["context"], output: limits["output"]},
        modalities: %{input: modalities(input), output: modalities(output)},
        capabilities: %{
          tools: %{enabled: tools},
          streaming: %{tool_calls: tools},
          reasoning: %{enabled: reasoning}
        }
      })
    else
      :error
    end
  end

  def model(_, _), do: :error
  defp modalities(values), do: for(value <- values, kind = @modalities[value], do: kind)
end
