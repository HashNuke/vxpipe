defmodule Vxpipe.CallEngine.DataRequest.Plan do
  @moduledoc "Checks that each data request action has a published, unseeded operator binding."
  alias Vxpipe.CallEngine.Flow.DataRequest
  alias Vxpipe.CallEngine.Tool.DataRequest, as: Action

  def valid?(plan) do
    requests = Map.get(plan, :data_requests, %{})

    owners =
      for {key, %{tools: tools}} <- plan.participants,
          is_map(tools),
          {_, %{action: Action}} <- tools,
          do: key

    Enum.all?(plan.participants, fn {_, owner} ->
      match?(%{tools: tools} when is_map(tools), owner)
    end) and
      is_map(requests) and complete?(plan, requests) and
      Enum.sort(Map.keys(requests)) == Enum.sort(owners) and
      Enum.all?(requests, fn {key, binding} ->
        valid_binding?(binding, plan) and valid_scope?(key, binding, plan)
      end) and
      valid_ownership?(requests, plan)
  end

  defp complete?(_, requests) when requests == %{}, do: true

  defp complete?(%{call_variables: %{sections: sections}, participants: participants}, _)
       when is_map(sections) do
    Enum.all?(participants, fn {_, owner} ->
      match?(
        %{variable_permissions: %{grants: grants}, transfers: transfers}
        when is_map(grants) and is_list(transfers),
        owner
      )
    end)
  end

  defp complete?(_, _), do: false

  defp valid_ownership?(requests, _) when requests == %{}, do: true

  defp valid_ownership?(requests, plan) do
    participants =
      Map.new(plan.participants, fn {key, owner} ->
        case Map.fetch(requests, key) do
          {:ok, binding} ->
            {key,
             %{owner | tools: Map.put(owner.tools, "data_request", %{settings: binding.settings})}}

          _ ->
            {key, owner}
        end
      end)

    DataRequest.validate(participants, plan.call_variables.sections) == :ok
  end

  defp valid_scope?(key, binding, plan) do
    owner = Map.fetch!(plan.participants, key)

    match?(
      %{name: "data_request", type: :platform, action: Action, conversation_mode: :non_blocking},
      owner.tools["data_request"]
    ) and
      voice_path?(owner) and valid_settings?(binding.settings) and
      Enum.all?(binding.outputs, fn {section, values} ->
        is_list(values) and is_list(binding.destination.fields[section]) and
          Enum.all?(values, fn value ->
            value in Map.get(binding.destination.fields, section, []) and
              Enum.all?(plan.data_requests, fn
                {^key, _} ->
                  true

                {_, %{settings: %DataRequest{success_field: field}}} ->
                  field != %{section: section, variable: value}

                _ ->
                  false
              end)
          end)
      end)
  end

  # Call startup validates each selected adapter. A missing selection is
  # legal for other participants, but a requester must be able to resume.
  defp voice_path?(%{
         kind: :agent,
         model_type: type,
         capabilities: %{
           model_inference: model,
           text_to_speech: voice,
           speech_to_speech: native
         }
       }) do
    voice?(type, model != nil, voice != nil, native != nil)
  end

  defp voice_path?(_), do: false

  @doc false
  def voice?(:llm, true, true, false), do: true
  def voice?(:speech_to_speech, false, false, true), do: true
  def voice?(_, _, _, _), do: false

  defp valid_settings?(settings) do
    DataRequest.settings(
      "data_request",
      :platform,
      "data_request",
      %{settings: Map.from_struct(settings)},
      []
    ) == {:ok, settings}
  end

  defp valid_binding?(
         %{
           flow: %{flow_id: id, name: name, published_version: version},
           destination: %{
             tenant: tenant,
             id: dest_id,
             revision: revision,
             url: url,
             fields: fields
           },
           settings: %DataRequest{
             export_approved: true,
             url: url,
             success_field: %{section: section, variable: variable}
           },
           outputs: outputs
         },
         plan
       ) do
    id == plan.flow_id and tenant == plan.tenant_id and is_binary(name) and name != "" and
      is_binary(dest_id) and dest_id != "" and positive?(revision) and positive?(version) and
      is_map(outputs) and is_map(fields) and is_list(outputs[section]) and
      variable in outputs[section] and
      is_list(fields[section]) and variable in fields[section] and
      unseeded?(plan.call_variables.sections[section], variable)
  end

  defp valid_binding?(_, _), do: false
  defp unseeded?(%{value: nil}, _), do: true
  defp unseeded?(%{value: value}, name) when is_map(value), do: not Map.has_key?(value, name)
  defp unseeded?(_, _), do: false
  @doc false
  def positive?(value), do: is_integer(value) and value > 0
end
