defmodule Vxpipe.Artifacts.S3Endpoint do
  @moduledoc "Validates custom S3 endpoints for both call documents and recordings."

  def options(settings, error) do
    case Keyword.get(settings, :endpoint) do
      value when value in [nil, ""] ->
        {:ok, []}

      value when is_binary(value) ->
        parse_endpoint(value, Keyword.get(settings, :virtual_host, false), error)

      _invalid ->
        {:error, error}
    end
  end

  defp parse_endpoint(value, virtual_host, error) do
    case URI.new(value) do
      {:ok,
       %URI{
         scheme: scheme,
         host: host,
         port: port,
         path: path,
         query: nil,
         fragment: nil,
         userinfo: nil
       }}
      when scheme in ["http", "https"] and is_binary(host) and host != "" and
             port in 1..65_535 and path in [nil, "", "/"] ->
        {:ok,
         [
           scheme: scheme <> "://",
           host: host,
           port: port,
           virtual_host: virtual_host
         ]}

      _invalid ->
        {:error, error}
    end
  end
end
