defmodule Vxpipe.Calls.FlowVoiceSummaries do
  @moduledoc """
  Selected-voice display summaries cached per flow revision.

  A row is keyed by flow id plus a field key: `JSON.stringify([participantId,
  capability])` for participant `text_to_speech` / `speech_to_speech` voices,
  `JSON.stringify([capability])` for the defaults-section voice, or
  `JSON.stringify(["opening_audio"])` for the call-level opening audio voice.
  The model is not part of the key. Rows never expire; a row is used only while
  its provider, credential name and voice id match the field's current value,
  otherwise the field is resolved again and the row overwritten. Only the latest
  revision may write rows; historical reads resolve without mutating current rows.

  Saving a revision performs no provider calls. A save moves rows for renamed
  participants and prunes rows for fields that no longer exist. Tenant
  isolation follows the flow's tenant.
  """

  alias Vxpipe.Calls.{FlowAuthorization, FlowRevision, Repositories}

  @capabilities ["text_to_speech", "speech_to_speech"]

  @doc "Field key for a participant voice capability."
  @spec field_key(String.t(), String.t()) :: String.t()
  def field_key(participant_id, capability), do: JSON.encode!([participant_id, capability])

  @doc "Field key for a defaults-section voice capability."
  @spec defaults_field_key(String.t()) :: String.t()
  def defaults_field_key(capability), do: JSON.encode!([capability])

  @doc "Field key for the call-level opening audio voice."
  @spec opening_audio_key() :: String.t()
  def opening_audio_key, do: JSON.encode!(["opening_audio"])

  @doc "Voice fields of a stored revision source, in stable order."
  @spec voice_fields(map()) :: [
          %{
            field_key: String.t(),
            participant: String.t() | nil,
            capability: String.t(),
            provider: String.t(),
            credential_name: String.t(),
            model: String.t(),
            voice_id: String.t()
          }
        ]
  def voice_fields(source) when is_map(source) do
    defaults_parent = value(source, "defaults")
    defaults = value(defaults_parent, "capabilities")
    default_model_type = value(defaults_parent, "model_type")
    participants = value(source, "participants") || %{}

    agents =
      for {id, agent} <- Enum.sort(participants),
          value(agent, "type") == "agent",
          use <-
            Vxpipe.CallEngine.Flow.CapabilityRequirements.voice_uses(
              value(agent, "model_type"),
              default_model_type,
              value(agent, "capabilities"),
              defaults,
              to_string(id)
            ),
          kind = Atom.to_string(use.kind),
          field = voice_field(use.selection, kind, field_key(to_string(id), kind), to_string(id)),
          do: field

    initial_human =
      value(value(source, "incoming_call"), "caller") ||
        value(value(source, "outgoing_call"), "callee")

    humans =
      for {id, human} <- Enum.sort(participants),
          key = to_string(id),
          key != initial_human,
          value(human, "type") == "human",
          transfer_connection?(value(human, "connection")),
          selection =
            value(value(human, "capabilities"), "text_to_speech") ||
              value(defaults, "text_to_speech"),
          field = voice_field(selection, "text_to_speech", field_key(key, "text_to_speech"), key),
          do: field

    default_fields =
      for kind <- @capabilities,
          field = voice_field(value(defaults, kind), kind, defaults_field_key(kind), "defaults"),
          do: field

    opening = value(source, "opening_audio")

    opening_field =
      if value(opening, "type") == "text" do
        selection = value(opening, "text_to_speech") || value(defaults, "text_to_speech")
        voice_field(selection, "text_to_speech", opening_audio_key(), nil)
      end

    agents ++ humans ++ default_fields ++ List.wrap(opening_field)
  end

  def voice_fields(_), do: []

  defp transfer_connection?(connection) do
    case {value(connection, "service"), value(connection, "mode"), value(connection, "admission")} do
      {"web", "receive", "transfer"} ->
        true

      {service, "dial", admission} when is_binary(service) and service not in ["", "web"] ->
        admission in [nil, "transfer"]

      _other ->
        false
    end
  end

  @doc "Projects cached voice summaries for an already authorized revision."
  def cached(%FlowRevision{} = stored, repository) do
    empty = %{participants: %{}, defaults: %{}}

    case voice_fields(stored.source) do
      [] ->
        {:ok, empty}

      fields ->
        with {:ok, by_key} <- rows_by_field(repository, stored) do
          {:ok, Enum.reduce(fields, empty, &put_cached_field(&1, &2, by_key))}
        end
    end
  rescue
    _error -> {:error, :voice_summary_unavailable}
  catch
    :exit, _reason -> {:error, :voice_summary_unavailable}
  end

  @doc """
  Returns the display summary for every voice field of one flow revision.

  Rows that are missing or no longer match are resolved through the voice
  catalog `get` path and upserted when this revision is still the latest.
  Historical revisions resolve without mutating current rows. Unresolvable
  fields resolve to no summary and never fail the request, and misses are
  never cached.
  """
  @spec list(term(), String.t(), String.t(), pos_integer(), keyword()) ::
          {:ok, %{summaries: %{String.t() => map() | nil}}} | {:error, term()}
  def list(authority, tenant_key, flow_id, revision, options \\ []) do
    with :ok <- FlowAuthorization.authorize(authority, :read, tenant_key),
         true <- valid_revision?(revision),
         {:ok, repository} <- Repositories.fetch(options, :flow_repository),
         {:ok, stored} <-
           Repositories.call(repository, :fetch_revision, [tenant_key, flow_id, revision]),
         true <- stored.tenant_key == tenant_key and stored.flow_id == flow_id,
         {:ok, latest?} <- latest_revision?(repository, tenant_key, flow_id, revision),
         {:ok, summaries} <-
           summaries(authority, tenant_key, stored, repository, latest?, options) do
      {:ok, %{summaries: summaries}}
    else
      false -> {:error, :not_found}
      {:error, :not_found} -> {:error, :not_found}
      {:error, _reason} = error -> error
    end
  end

  @doc "Drops unknown, malformed and self-mapping participant renames."
  @spec normalize_renames(term()) :: %{String.t() => String.t()}
  def normalize_renames(renames) when is_map(renames) do
    Map.new(renames, fn
      {old, new} when is_binary(old) and is_binary(new) -> {old, new}
      _invalid -> {nil, nil}
    end)
    |> Map.delete(nil)
    |> Enum.filter(fn {old, new} ->
      old != new and identifier?(old) and identifier?(new)
    end)
    |> Map.new()
  end

  def normalize_renames(_renames), do: %{}

  @doc "Moves a summary field key through participant renames. Chains and swaps stay correct."
  @spec moved_field_key(String.t(), %{String.t() => String.t()}) :: String.t() | nil
  def moved_field_key(field_key, renames) when is_binary(field_key) and is_map(renames) do
    case JSON.decode(field_key) do
      {:ok, [participant, capability]} when is_binary(participant) and is_binary(capability) ->
        case Map.fetch(renames, participant) do
          {:ok, new} -> JSON.encode!([new, capability])
          # A rename may reuse a deleted participant's key in the same save.
          :error -> unless participant in Map.values(renames), do: field_key
        end

      _single_or_invalid ->
        field_key
    end
  end

  defp latest_revision?(repository, tenant_key, flow_id, revision) do
    case Repositories.call(repository, :next_revision, [tenant_key, flow_id]) do
      {:ok, next} when is_integer(next) and next >= 1 -> {:ok, revision == next - 1}
      {:error, _reason} = error -> error
    end
  end

  defp summaries(authority, tenant, stored, repository, latest?, options) do
    with {:ok, by_key} <- rows_by_field(repository, stored) do
      resolve = Keyword.get(options, :voice_resolver, &default_resolver/5)

      lookup = fn field ->
        scope = Map.take(field, [:provider, :model, :capability, :credential_name])

        with {:ok, voice} when is_map(voice) <-
               resolve.(authority, tenant, scope, field.voice_id, options),
             true <- value(voice, "id") == field.voice_id,
             {:ok, display} <- normalize_display(voice),
             response when is_map(response) <- to_response(display, field) do
          if latest?, do: store(repository, tenant, stored, field, display)
          response
        else
          _ -> nil
        end
      end

      result =
        for field <- voice_fields(stored.source),
            response = cached_response(by_key[field.field_key], field) || lookup.(field),
            into: %{},
            do: {field.field_key, response}

      {:ok, result}
    end
  end

  defp rows_by_field(repository, stored) do
    with {:ok, rows} <-
           Repositories.call(repository, :fetch_voice_summaries, [
             stored.tenant_key,
             stored.flow_id
           ]) do
      {:ok, Map.new(rows, &{&1.field_key, &1})}
    end
  end

  defp put_cached_field(field, projection, by_key) do
    summary = cached_response(by_key[field.field_key], field)
    capability = field.capability

    cond do
      field.participant == nil ->
        Map.put(projection, :opening_audio, summary)

      field.field_key == defaults_field_key(capability) ->
        put_in(projection.defaults[capability], summary)

      true ->
        update_in(projection.participants, fn participants ->
          Map.update(participants, field.participant, %{capability => summary}, fn voices ->
            Map.put(voices, capability, summary)
          end)
        end)
    end
  end

  defp cached_response(%{provider: p, credential_name: n, voice_id: id, summary: summary}, field)
       when p == field.provider and n == field.credential_name and id == field.voice_id do
    case decode_display(summary) do
      {:ok, display} -> to_response(display, field)
      :miss -> nil
    end
  end

  defp cached_response(_, _), do: nil

  defp store(repository, tenant_key, stored, field, display) do
    Repositories.call(repository, :upsert_voice_summary, [
      tenant_key,
      stored.flow_id,
      stored.revision,
      %{
        field_key: field.field_key,
        provider: field.provider,
        credential_name: field.credential_name,
        voice_id: field.voice_id,
        summary: JSON.encode!(display),
        updated_at: DateTime.utc_now()
      }
    ])

    :ok
  rescue
    _error -> :ok
  catch
    _, _ -> :ok
  end

  defp default_resolver(authority, tenant, scope, id, options),
    do: Vxpipe.Calls.VoiceCatalog.request(authority, tenant, scope, {:get, id}, %{}, options)

  defp voice_field(selection, capability, key, participant) do
    with provider when is_binary(provider) <- value(selection, "provider"),
         model when is_binary(model) <- value(selection, "model"),
         id when is_binary(id) and id != "" <-
           selected_voice(provider, capability, model, value(selection, "options") || %{}) do
      %{
        capability: capability,
        provider: provider,
        credential_name: credential_name(selection),
        model: model,
        voice_id: id,
        participant: participant,
        field_key: key
      }
    else
      _ -> nil
    end
  end

  # The voice option key is provider/model-specific (for example "speaker" for
  # Rime Coda, otherwise "voice"). The mapping comes from the installed adapter
  # catalog so saving performs no network calls. Unknown models fall back to
  # the common voice keys.
  defp selected_voice(provider, capability, model, options) do
    kind = if capability == "text_to_speech", do: :tts, else: :sts

    with {:ok, adapter} <- Vxpipe.Providers.Registry.resolve_capability(provider, kind),
         %{voices: %{parameter: parameter} = voices} <-
           Enum.find(adapter.models(), &(&1.id == model)),
         id when is_binary(id) and id != "" <-
           selected_or_default(options, parameter, voices) do
      id
    else
      _ -> fallback_voice(options)
    end
  end

  defp selected_or_default(options, parameter, voices) do
    case value(options, parameter) do
      id when is_binary(id) and id != "" ->
        id

      _missing ->
        default_voice(voices)
    end
  end

  defp default_voice(%{type: :free_text, default: default})
       when is_binary(default) and default != "",
       do: default

  defp default_voice(%{type: :list, values: [%{} | _] = values}) do
    case Enum.find(values, &(&1[:default] == true or &1["default"] == true)) do
      %{id: id} when is_binary(id) and id != "" -> id
      %{"id" => id} when is_binary(id) and id != "" -> id
      _first -> with [%{} = first | _] <- values, do: voice_value_id(first)
    end
  end

  defp default_voice(_voices), do: nil

  defp voice_value_id(%{id: id}) when is_binary(id), do: id
  defp voice_value_id(%{"id" => id}) when is_binary(id), do: id
  defp voice_value_id(_voice), do: nil

  defp fallback_voice(options) do
    Enum.find_value(["voice", "speaker", "voice_id"], fn key ->
      case value(options, key) do
        id when is_binary(id) and id != "" -> id
        _missing -> nil
      end
    end)
  end

  defp credential_name(selection) do
    case value(selection, "credential_name") do
      name when is_binary(name) and name != "" -> name
      _missing -> "default"
    end
  end

  defp decode_display(summary) do
    with {:ok, voice} <- JSON.decode(summary),
         {:ok, display} <- normalize_display(voice) do
      {:ok, display}
    else
      _ -> :miss
    end
  end

  defp normalize_display(voice) when is_map(voice) do
    with name when is_binary(name) <- value(voice, "name"),
         true <- text?(name, 256),
         attributes when is_list(attributes) <- value(voice, "attributes"),
         true <- attributes_presentable?(attributes) do
      {:ok,
       %{
         "name" => name,
         "attributes" =>
           Enum.map(attributes, fn attr ->
             %{
               "key" => value(attr, "key"),
               "label" => value(attr, "label"),
               "value" => value(attr, "value")
             }
           end)
       }}
    else
      _invalid -> :error
    end
  end

  defp normalize_display(_voice), do: :error

  defp to_response(display, field) do
    if Enum.all?([field.voice_id, field.provider, field.credential_name], &text?(&1, 128)) do
      Map.merge(display, %{
        "id" => field.voice_id,
        "provider" => field.provider,
        "credential_name" => field.credential_name
      })
    end
  end

  defp attributes_presentable?(attributes)
       when is_list(attributes) and length(attributes) <= 20 do
    Enum.all?(attributes, fn
      attr when is_map(attr) ->
        text?(value(attr, "key"), 128) and text?(value(attr, "label"), 128) and
          is_binary(value(attr, "value")) and byte_size(value(attr, "value")) <= 128

      _invalid ->
        false
    end)
  end

  defp attributes_presentable?(_attributes), do: false

  defp text?(value, limit),
    do: is_binary(value) and byte_size(value) >= 1 and byte_size(value) <= limit

  # Portable JSON has string keys; installed adapters return the same fields with atom keys.
  @keys Map.new(
          ~w(defaults participants model_type capabilities text_to_speech speech_to_speech opening_audio
                  type provider model credential_name options voice speaker voice_id id name attributes key label value
                  incoming_call outgoing_call caller callee connection service mode admission)a,
          &{Atom.to_string(&1), &1}
        )
  defp value(map, key) when is_map(map), do: Map.get(map, key, Map.get(map, @keys[key]))
  defp value(_, _), do: nil

  defp valid_revision?(revision), do: is_integer(revision) and revision in 1..2_147_483_647

  defp identifier?(value), do: Regex.match?(~r/\A[A-Za-z0-9_-]{1,128}\z/, value)
end
