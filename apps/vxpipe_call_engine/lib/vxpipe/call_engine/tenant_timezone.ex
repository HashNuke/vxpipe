defmodule Vxpipe.CallEngine.TenantTimezone do
  @moduledoc """
  IANA timezone validation and conversion for tenant-scoped platform tools.
  """

  @doc """
  Validates an IANA timezone name.

  Returns `{:ok, normalized}` or `{:error, :invalid_timezone}`.
  """
  @spec validate(term()) :: {:ok, String.t()} | {:error, :invalid_timezone}
  def validate(timezone) when is_binary(timezone) do
    trimmed = String.trim(timezone)

    if trimmed != "" and known?(trimmed) do
      {:ok, trimmed}
    else
      {:error, :invalid_timezone}
    end
  end

  def validate(_timezone), do: {:error, :invalid_timezone}

  @doc """
  Shifts a UTC DateTime into the tenant timezone (with DST).
  """
  @spec shift(DateTime.t(), String.t()) :: {:ok, DateTime.t()} | {:error, :invalid_timezone}
  def shift(%DateTime{} = datetime, timezone) when is_binary(timezone) do
    trimmed = String.trim(timezone)

    case DateTime.shift_zone(datetime, trimmed, Tz.TimeZoneDatabase) do
      {:ok, _shifted} = ok -> ok
      {:error, _reason} -> {:error, :invalid_timezone}
    end
  end

  def shift(_datetime, _timezone), do: {:error, :invalid_timezone}

  defp known?(timezone) do
    match?({:ok, _}, Tz.PeriodsProvider.periods(timezone))
  end
end
