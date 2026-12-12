defmodule Vxpipe.Calls.FlowErrors do
  @moduledoc """
  Shared, value-free public errors for flow reading and authoring transports.

  Only validator/compiler details supply reason text. Service failures use fixed
  explanations; exception messages, provider payloads and arbitrary details never
  enter the response. Historical compiler errors use the same projection.
  """
  alias Vxpipe.CallEngine.Error

  @draft_codes [:missing_model_selection, :opening_model_conflict] ++
                 Vxpipe.Calls.FlowCallerIds.codes()
  @public_draft_codes Enum.map(@draft_codes, &Atom.to_string/1)

  @failures %{
    phone_number_in_use:
      {409, "This phone number is already assigned to another published flow."},
    provider_service_forbidden: {403, "This tenant cannot use the selected provider service."},
    provider_credential_unavailable:
      {422, "No usable credential is available for this provider."},
    telephony_caller_id_missing: {422, "The telephony service has no outbound caller ID number."},
    invalid_telephony_route:
      {422, "The phone number is not routable through the selected service."},
    private_flow_material: {422, "must not contain credentials or secrets"},
    revision_conflict: {409, "The flow changed while saving. Reload the latest revision."}
  }

  @spec response(term()) :: {pos_integer(), map()}
  def response(%Error{code: :phone_numbers_unavailable}),
    do:
      {503,
       %{
         code: "phone_numbers_unavailable",
         reason: "The service voice inventory is unavailable.",
         retryable: true
       }}

  def response(%Error{code: code} = error) do
    case Map.fetch(@failures, code) do
      {:ok, {status, reason}} ->
        {status, field_error(code, error.details, consumer_reason(code, error.details, reason))}

      :error ->
        {422, project(error)}
    end
  end

  def response({:flow_not_publishable, errors}) do
    issues = validation_errors(errors)
    first = List.first(issues)

    error =
      first || field_error(:flow_not_publishable, %{}, "The revision cannot be published.")

    {409, error |> Map.put(:code, "flow_not_publishable") |> Map.put(:validation_errors, issues)}
  end

  def response(:revision_generation_exhausted), do: response(:revision_conflict)

  def response(code) when is_map_key(@failures, code) do
    {status, reason} = Map.fetch!(@failures, code)
    {status, field_error(code, %{}, reason)}
  end

  def response(:invalid_flow_source),
    do: {422, field_error(:invalid_flow, %{}, "must be a JSON object")}

  def response(:invalid_api_key), do: {401, %{code: "invalid_api_key"}}

  def response(reason)
      when reason in [
             :forbidden,
             :insufficient_scope,
             :tenant_access_forbidden,
             :authoring_authority_required
           ],
      do: {403, %{code: "authoring_forbidden"}}

  def response(reason) when reason in [:invalid_request, :invalid_tenant_key],
    do: {400, %{code: "invalid_request"}}

  def response(reason) when reason in [:not_found, :tenant_not_found],
    do: {404, %{code: "flow_not_found"}}

  def response(_reason), do: {503, %{code: "flow_authoring_unavailable"}}

  @doc "Projects directory and source-read failures without authoring-specific errors."
  @spec read_response(term()) :: {pos_integer(), map()}
  def read_response(:invalid_api_key), do: {401, %{code: "invalid_api_key"}}

  def read_response(reason)
      when reason in [
             :forbidden,
             :insufficient_scope,
             :tenant_access_forbidden,
             :installation_operator_required
           ],
      do: {403, %{code: "authoring_forbidden"}}

  def read_response(:tenant_not_found), do: {404, %{code: "tenant_not_found"}}

  def read_response(reason) when reason in [:not_found, :flow_not_found],
    do: {404, %{code: "flow_not_found"}}

  def read_response(reason) when reason in [:invalid_request, :invalid_tenant_key],
    do: {400, %{code: "invalid_request"}}

  def read_response(reason) when reason in [:invalid_page, :invalid_tenant_page_request],
    do: {422, %{code: "invalid_page"}}

  def read_response(:flow_page_out_of_range), do: {422, %{code: "page_out_of_range"}}
  def read_response(_reason), do: {503, %{code: "flow_directory_unavailable"}}

  @doc "Projects every recognized draft issue, including older stored error maps."
  def validation_errors(errors) when is_list(errors), do: Enum.map(errors, &project/1)
  def validation_errors(_invalid), do: []

  defp project(%Error{code: code, details: details})
       when code in @draft_codes,
       do: draft_issue(code, details)

  defp project(%{"code" => code, "details" => details})
       when code in @public_draft_codes,
       do: draft_issue(code, details)

  defp project(%Error{code: code, details: details})
       when code in [:invalid_flow, :unsupported_call_plan],
       do: validator_error(code, details)

  defp project(%{"code" => code, "details" => details})
       when code in ["invalid_flow", "unsupported_call_plan"],
       do: validator_error(code, details)

  defp project(%Error{code: :flow_resolution_failed, details: details}),
    do: validator_error(:unsupported_call_plan, details)

  defp project(%{"code" => "flow_resolution_failed", "details" => details}),
    do: validator_error(:unsupported_call_plan, details)

  defp project(%Error{code: :unsupported_agent_protocol, details: details}),
    do: protocol_error(details)

  defp project(%{"code" => "unsupported_agent_protocol", "details" => details}),
    do: protocol_error(details)

  defp project(_error),
    do: field_error(:invalid_flow, %{}, "The flow could not be validated.")

  defp protocol_error(details) do
    path = if is_map(details), do: Map.get(details, "path", []), else: []

    reason =
      if is_list(path) and List.last(path) == "tools" do
        "Idle requires an LLM agent. Remove Idle or choose LLM + Text-to-Speech in Models."
      else
        "The agent reply configuration could not be validated. Review the highlighted settings."
      end

    details =
      if is_map(details) and is_list(path) and List.last(path) == "model_inference",
        do: Map.put(details, "path", path ++ ["model"]),
        else: details

    field_error(:unsupported_call_plan, details, reason)
  end

  defp validator_error(code, details) when is_map(details) do
    reason = Map.get(details, "reason")
    reason = if is_binary(reason), do: reason, else: "The flow could not be validated."
    field_error(code, details, reason)
  end

  defp validator_error(code, _details),
    do: field_error(code, %{}, "The flow could not be validated.")

  defp draft_issue(code, details) when is_map(details) do
    reason = Map.get(details, "reason")
    reason = if is_binary(reason) and reason != "", do: reason, else: draft_fallback(code)
    field_error(code, details, reason)
  end

  defp draft_issue(code, _details), do: field_error(code, %{}, draft_fallback(code))

  defp draft_fallback(:opening_model_conflict),
    do: "Spoken text requires a call-wide text-to-speech model before publication."

  defp draft_fallback("opening_model_conflict"),
    do: "Spoken text requires a call-wide text-to-speech model before publication."

  defp draft_fallback(_code), do: "A required model selection is missing."

  defp consumer_reason(code, %{"consumers" => consumers}, reason)
       when code in [:provider_credential_unavailable, :provider_service_forbidden] and
              is_list(consumers) do
    owners =
      for %{"owner" => owner} <- consumers, is_binary(owner), uniq: true, do: path_segment(owner)

    case owners do
      [] -> reason
      _ -> reason <> " Required by " <> Enum.join(owners, ", ") <> "."
    end
  end

  defp consumer_reason(_code, _details, reason), do: reason

  defp field_error(code, details, reason) do
    path = if is_map(details), do: Map.get(details, "path", []), else: []
    path = if is_list(path), do: Enum.map(path, &path_segment/1), else: []
    %{code: to_string(code), path: path, reason: reason}
  end

  # Unknown source keys can themselves contain a URL or secret payload. Only
  # identifier-shaped path segments are useful for locating an editor field.
  defp path_segment(digit) when digit in ["*", "#"], do: digit

  defp path_segment(segment) when is_binary(segment) do
    if Regex.match?(~r/\A[A-Za-z0-9_-]{1,128}\z/, segment), do: segment, else: "<invalid-key>"
  end

  defp path_segment(_segment), do: "<invalid-key>"
end
