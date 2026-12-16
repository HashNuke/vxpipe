defmodule Vxpipe.Calls.VariableSnapshot do
  @moduledoc "An immutable full Call Variables snapshot accepted for private archival."

  alias Vxpipe.Calls.ArchiveSanitizer

  @derive {Inspect, except: [:sections]}
  @external_fields [:request_id, :success, :changed_paths_by_section]
  @attribution_fields @external_fields ++
                        [
                          :command_id,
                          :participant_id,
                          :activation_id,
                          :source_participant_id,
                          :correlation_id,
                          :source,
                          :event_id,
                          :changed_paths,
                          :section,
                          :section_revision
                        ]
  @required_fields [
    :id,
    :kind,
    :tenant_key,
    :call_id,
    :room_id,
    :incarnation_id,
    :global_revision,
    :sections,
    :source_policy,
    :occurred_at
  ]
  @enforce_keys @required_fields
  defstruct @required_fields ++ @attribution_fields

  @type kind :: :baseline | :update
  @type section_snapshot :: %{revision: non_neg_integer(), value: nil | map()}
  @type t :: %__MODULE__{
          id: String.t(),
          kind: kind(),
          tenant_key: String.t(),
          call_id: String.t(),
          room_id: String.t(),
          incarnation_id: String.t(),
          global_revision: non_neg_integer(),
          sections: %{String.t() => section_snapshot()},
          source_policy: map(),
          occurred_at: DateTime.t(),
          command_id: nil | String.t(),
          participant_id: nil | String.t(),
          activation_id: nil | String.t(),
          source_participant_id: nil | String.t(),
          correlation_id: nil | String.t(),
          source: nil | :model | :dtmf | :api | :data_request,
          request_id: String.t() | nil,
          success: boolean() | nil,
          changed_paths_by_section: map() | nil,
          event_id: nil | String.t(),
          changed_paths: nil | [[String.t()]],
          section: nil | String.t(),
          section_revision: nil | pos_integer()
        }

  @spec new(keyword()) :: {:ok, t()} | {:error, :invalid_variable_snapshot}
  def new(attributes) when is_list(attributes) do
    with {:ok, attributes} <-
           Keyword.validate(attributes, @required_fields ++ @attribution_fields),
         :ok <- required(attributes),
         :ok <- validate_identity(attributes),
         :ok <- validate_sections(attributes),
         :ok <- validate_kind(attributes),
         {:ok, attributes} <- canonicalize_json(attributes) do
      {:ok, struct!(__MODULE__, attributes)}
    else
      _invalid -> {:error, :invalid_variable_snapshot}
    end
  end

  def new(_attributes), do: {:error, :invalid_variable_snapshot}

  defp required(attributes) do
    if Enum.all?(@required_fields, &Keyword.has_key?(attributes, &1)),
      do: :ok,
      else: {:error, :missing_field}
  end

  defp validate_identity(attributes) do
    fields = [:id, :tenant_key, :call_id, :room_id, :incarnation_id]

    if Enum.all?(fields, fn field ->
         value = Keyword.fetch!(attributes, field)
         is_binary(value) and byte_size(value) > 0 and byte_size(value) <= 256
       end) and match?(%DateTime{}, Keyword.fetch!(attributes, :occurred_at)) and
         is_map(Keyword.fetch!(attributes, :source_policy)) do
      :ok
    else
      {:error, :invalid_identity}
    end
  end

  defp validate_sections(attributes) do
    global_revision = Keyword.fetch!(attributes, :global_revision)
    sections = Keyword.fetch!(attributes, :sections)

    valid_sections? =
      is_map(sections) and
        Enum.all?(sections, fn
          {name, %{revision: revision, value: value}}
          when is_binary(name) and is_integer(revision) and revision >= 0 and
                 (is_nil(value) or is_map(value)) ->
            true

          _invalid ->
            false
        end)

    if is_integer(global_revision) and global_revision >= 0 and valid_sections?,
      do: :ok,
      else: {:error, :invalid_sections}
  end

  defp validate_kind(attributes) do
    case Keyword.fetch!(attributes, :kind) do
      :baseline -> validate_baseline(attributes)
      :update -> validate_update(attributes)
      _invalid -> {:error, :invalid_kind}
    end
  end

  defp validate_baseline(attributes) do
    if Keyword.fetch!(attributes, :global_revision) == 0 and
         Enum.all?(@attribution_fields, &(Keyword.get(attributes, &1) == nil)) do
      :ok
    else
      {:error, :invalid_baseline}
    end
  end

  defp validate_update(attributes) do
    if attributes[:source] in [:api, :data_request],
      do: external(attributes),
      else: participant_update(attributes)
  end

  defp external(attributes) do
    paths = attributes[:changed_paths_by_section]
    sections = attributes[:sections]

    omitted = [
      :participant_id,
      :activation_id,
      :source_participant_id,
      :changed_paths,
      :section,
      :section_revision
    ]

    if attributes[:global_revision] > 0 and Enum.all?(omitted, &is_nil(attributes[&1])) and
         Enum.all?([:command_id, :correlation_id, :event_id], &identifier?(attributes[&1])) and
         external_origin?(attributes[:source], attributes[:request_id], attributes[:success]) and
         is_map(paths) and map_size(paths) > 0 and
         Enum.all?(paths, fn {name, changed} ->
           is_list(changed) and valid_paths?(changed) and
             match?(%{revision: revision} when revision > 0, Map.get(sections, name))
         end), do: :ok, else: {:error, :invalid_update}
  end

  defp identifier?(value), do: is_binary(value) and byte_size(value) in 1..256
  defp external_origin?(:api, nil, nil), do: true

  defp external_origin?(:data_request, id, success)
       when is_binary(id) and (is_nil(success) or is_boolean(success)),
       do:
         Regex.match?(
           ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/,
           id
         )

  defp external_origin?(_, _, _), do: false

  defp participant_update(attributes) do
    string_fields =
      @attribution_fields -- (@external_fields ++ [:section_revision, :source, :changed_paths])

    section_revision = Keyword.get(attributes, :section_revision)

    if Enum.all?(@external_fields, &is_nil(attributes[&1])) and
         valid_paths?(Keyword.get(attributes, :changed_paths)) and
         Keyword.get(attributes, :source) in [:model, :dtmf] and
         Keyword.fetch!(attributes, :global_revision) > 0 and
         is_integer(section_revision) and section_revision > 0 and
         Enum.all?(string_fields, fn field ->
           value = Keyword.get(attributes, field)
           is_binary(value) and byte_size(value) > 0 and byte_size(value) <= 256
         end) do
      :ok
    else
      {:error, :invalid_update}
    end
  end

  defp valid_paths?(nil), do: true

  defp valid_paths?(paths) when is_list(paths),
    do:
      Enum.all?(
        paths,
        &(is_list(&1) and &1 != [] and Enum.all?(&1, fn key -> is_binary(key) end))
      )

  defp valid_paths?(_), do: false

  defp canonicalize_json(attributes) do
    sections =
      attributes
      |> Keyword.fetch!(:sections)
      |> Map.new(fn {name, section} ->
        {name, %{section | value: canonical_json(section.value)}}
      end)

    canonical =
      attributes
      |> Keyword.put(:sections, sections)
      |> Keyword.put(
        :source_policy,
        attributes
        |> Keyword.fetch!(:source_policy)
        |> canonical_json()
        |> ArchiveSanitizer.sanitize()
      )

    {:ok, canonical}
  rescue
    _error -> {:error, :not_json_safe}
  end

  defp canonical_json(value), do: value |> JSON.encode!() |> JSON.decode!()
end
