defmodule Vxpipe.Artifacts.S3DocumentConfiguration do
  @moduledoc "Builds validated S3-compatible options for immutable document storage."

  @spec build(keyword()) :: {:ok, keyword()} | {:error, atom()}
  def build(settings) when is_list(settings) do
    with {:ok, bucket} <- bucket(settings),
         {:ok, region_options} <- region_options(settings),
         {:ok, endpoint_options} <-
           Vxpipe.Artifacts.S3Endpoint.options(settings, :invalid_document_endpoint) do
      {:ok,
       [
         bucket: bucket,
         client_options: [request_options: region_options ++ endpoint_options]
       ]}
    end
  end

  def build(_settings), do: {:error, :invalid_document_configuration}

  defp bucket(settings) do
    case Keyword.get(settings, :bucket) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _invalid -> {:error, :document_bucket_required}
    end
  end

  defp region_options(settings) do
    case Keyword.get(settings, :region) do
      value when value in [nil, ""] -> {:ok, []}
      value when is_binary(value) -> {:ok, [region: value]}
      _invalid -> {:error, :invalid_document_region}
    end
  end
end
