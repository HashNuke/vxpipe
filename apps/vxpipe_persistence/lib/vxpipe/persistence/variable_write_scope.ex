defmodule Vxpipe.Persistence.VariableWriteScope do
  @moduledoc "Literal section and top-level field grants shared by API writers and webhook destinations."

  def valid?(fields),
    do: is_map(fields) and map_size(fields) > 0 and Enum.all?(fields, &valid_section?/1)

  defp valid_section?({name, fields}) do
    is_binary(name) and String.valid?(name) and Regex.match?(~r/\A[A-Za-z0-9_-]{1,128}\z/, name) and
      is_list(fields) and
      fields != [] and
      Enum.all?(
        fields,
        &(is_binary(&1) and byte_size(&1) in 1..4096 and String.valid?(&1) and
            not String.contains?(&1, "\0"))
      )
  end
end
