defmodule Vxpipe.CallEngine.Flow.PromptVariable do
  @moduledoc false

  @simple_pattern ~r/\A[A-Za-z0-9_-]{1,128}\z/

  @spec canonical_text(String.t(), String.t()) :: String.t()
  def canonical_text(section, field) when is_binary(section) and is_binary(field) do
    if simple_name?(field) do
      "{{#{section}.#{field}}}"
    else
      "{{#{section}[#{JSON.encode!(field)}]}}"
    end
  end

  @spec compiled_reference(String.t(), String.t()) :: String.t()
  def compiled_reference(section, field) when is_binary(section) and is_binary(field) do
    if simple_name?(field) do
      "#{section}.#{field}"
    else
      "#{section}[#{JSON.encode!(field)}]"
    end
  end

  defp simple_name?(value) when is_binary(value) do
    Regex.match?(@simple_pattern, value)
  end
end
