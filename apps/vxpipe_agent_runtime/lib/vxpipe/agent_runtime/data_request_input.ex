defmodule Vxpipe.AgentRuntime.DataRequestInput do
  @moduledoc "Closed schemas for host-origin data changes and request lifecycle events."
  @id ~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,127}\z/
  @request ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/

  def valid?(event, %{"event_id" => id, "request_id" => request} = data)
      when is_binary(id) and is_binary(request) do
    Regex.match?(@id, id) and Regex.match?(@request, request) and payload?(event, data)
  end

  def valid?(_, _), do: false

  defp payload?(
         :call_variables_updated,
         %{"global_revision" => revision, "changes" => changes} = data
       )
       when is_integer(revision) and revision > 0 and is_map(changes) and not is_struct(changes) and
              map_size(changes) > 0 do
    (map_size(data) == 4 or (map_size(data) == 5 and is_boolean(data["success"]))) and
      Enum.all?(changes, fn {section, patch} ->
        is_binary(section) and is_map(patch) and not is_struct(patch) and map_size(patch) > 0 and
          json?(patch)
      end)
  end

  defp payload?(
         :data_request_status,
         %{"outcome" => outcome, "retries_remaining" => remaining, "retry_eligible" => retry} =
           data
       )
       when map_size(data) == 5 and is_integer(remaining) and remaining >= 0 do
    outcome in ["timeout", "delivery_failed", "invalidated", "retry"] and
      eligibility?(outcome == "timeout", remaining > 0, retry)
  end

  # A scheduled attempt and permission to invoke the tool are mutually exclusive.
  defp payload?(
         :data_request_status,
         %{
           "outcome" => "timeout",
           "retries_remaining" => remaining,
           "retry_eligible" => false,
           "retry_scheduled" => true
         } = data
       )
       when map_size(data) == 6 and is_integer(remaining) and remaining > 0,
       do: true

  defp payload?(_, _), do: false

  @doc false
  def eligibility?(true, true, true), do: true
  def eligibility?(_, _, false), do: true
  def eligibility?(_, _, _), do: false

  defp json?(value) when is_map(value) and not is_struct(value),
    do: Enum.all?(value, fn {key, item} -> is_binary(key) and json?(item) end)

  defp json?(value) when is_list(value), do: Enum.all?(value, &json?/1)

  defp json?(value),
    do: is_nil(value) or is_boolean(value) or is_number(value) or is_binary(value)
end
