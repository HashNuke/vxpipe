defmodule Vxpipe.Calls.TelephonyPlanBindings do
  @moduledoc false

  alias Vxpipe.CallEngine.{Error, ResolvedCallPlan}
  alias Vxpipe.CallEngine.Flow.ConnectionIntent
  alias Vxpipe.CallEngine.Telephony.ServiceReference
  alias Vxpipe.Calls.TelephonyServices

  @phone_number ~r/\A\+[1-9][0-9]{1,14}\z/

  def pin(%ResolvedCallPlan{} = plan, options) do
    with {:ok, services} <- resolve_services(plan, options) do
      bind_participants(plan, services, Keyword.get(options, :draft_validation, false))
    end
  end

  def with_active(%ResolvedCallPlan{} = plan, options, operation) do
    with {:ok, requirements} <- pinned_requirements(plan) do
      case requirements do
        [] ->
          operation.()

        [first | _] ->
          case TelephonyServices.with_active(plan.tenant_id, requirements, options, operation) do
            {:error, {:provider_credential_unavailable, path}} ->
              unavailable(path)

            {:error, {:telephony_caller_id_missing, path}} ->
              caller_id_missing(path)

            {:error, reason}
            when reason in [:repository_unavailable, :telephony_services_unavailable] ->
              unavailable(first.path)

            result ->
              result
          end
      end
    end
  end

  defp resolve_services(plan, options) do
    plan
    |> service_participants()
    |> Enum.uniq_by(fn {_ref, participant} -> participant.connection.service end)
    |> Enum.reduce_while({:ok, %{}}, fn {ref, participant}, {:ok, services} ->
      name = participant.connection.service

      case TelephonyServices.resolve(plan.tenant_id, name, options) do
        {:ok, snapshot} -> {:cont, {:ok, Map.put(services, name, snapshot.service)}}
        {:error, _} -> {:halt, unavailable(service_path(ref))}
      end
    end)
  end

  defp bind_participants(plan, services, draft?) do
    Enum.reduce_while(service_participants(plan), {:ok, plan}, fn {key, participant},
                                                                  {:ok, bound} ->
      service = Map.fetch!(services, participant.connection.service)

      from = outbound_from(plan, key, participant, service)

      cond do
        not ConnectionIntent.matches_login?(
          participant.connection.sip_credential_id,
          service.sip_credential_id
        ) ->
          {:halt, unavailable(["participants", key, "connection", "sip_credential_id"])}

        not supports_participant?(plan, key, participant, service) ->
          {:halt, unavailable(service_path(key))}

        participant.connection.mode != :dial or valid_origin?(service, from) or
            (draft? and not outbound_required?(plan, key)) ->
          participant = %{
            participant
            | telephony_service: TelephonyServices.reference(service),
              outbound_from: from
          }

          {:cont, {:ok, %{bound | participants: Map.put(bound.participants, key, participant)}}}

        outbound_required?(plan, key) ->
          {:halt, caller_id_missing(service_path(key))}

        true ->
          {:halt, caller_id_missing(caller_id_path(key))}
      end
    end)
  end

  defp supports_participant?(plan, key, participant, service) do
    with {:ok, connection} <- Vxpipe.Calls.TelephonyService.connection(service) do
      ConnectionIntent.accepts_type?(
        participant.connection.connection_type,
        Atom.to_string(connection.type)
      ) and
        (participant.connection.admission != :transfer or :transfer in connection.capabilities) and
        (:keypad in connection.capabilities or not keypad_required?(plan, key))
    else
      _ -> false
    end
  end

  defp keypad_required?(plan, key) do
    source = if key == plan.entry_caller, do: :caller, else: key

    Enum.any?(plan.participants, fn {_, owner} ->
      Enum.any?(owner.keypad_actions, &(&1.pressed_by == source))
    end)
  end

  defp outbound_from(_, _, %{connection: %{mode: :dial, admission: :transfer}}, %{
         provider: "asterisk",
         id: id
       }),
       do: id

  defp outbound_from(plan, key, participant, service) do
    if outbound_required?(plan, key), do: service.outbound_number, else: participant.outbound_from
  end

  defp valid_origin?(%{provider: "asterisk", id: id}, from), do: id == from
  defp valid_origin?(_, number), do: is_binary(number) and Regex.match?(@phone_number, number)

  defp pinned_requirements(plan) do
    plan
    |> service_participants()
    |> Enum.reduce_while({:ok, []}, fn {ref, participant}, {:ok, requirements} ->
      name = participant.connection.service

      case participant do
        %{telephony_service: %ServiceReference{tenant_id: tenant, name: ^name} = reference}
        when tenant == plan.tenant_id ->
          requirement = %{
            name: name,
            sip_credential_id: participant.connection.sip_credential_id,
            path: service_path(ref),
            reference: reference,
            outbound_required?: outbound_required?(plan, ref)
          }

          {:cont, {:ok, [requirement | requirements]}}

        _unbound ->
          {:halt, unavailable(service_path(ref))}
      end
    end)
    |> case do
      {:ok, requirements} -> {:ok, Enum.reverse(requirements)}
      error -> error
    end
  end

  defp service_participants(plan) do
    plan.participants
    |> Enum.filter(fn
      {_ref, %{connection: %{service: name}}} when is_binary(name) -> true
      _local -> false
    end)
    |> Enum.sort_by(fn {ref, participant} ->
      {participant.connection.service, not outbound_required?(plan, ref), ref}
    end)
  end

  defp outbound_required?(plan, ref), do: plan.direction == :outgoing and plan.entry_caller == ref

  defp service_path(ref), do: ["participants", ref, "connection", "service"]
  defp caller_id_path(ref), do: ["participants", ref, "connection", "caller_id"]

  defp unavailable(path) do
    {:error,
     Error.new(
       :provider_credential_unavailable,
       "The selected tenant provider credential is unavailable.",
       details: %{"path" => path}
     )}
  end

  @doc false
  def caller_id_missing(path) do
    {:error,
     Error.new(
       :telephony_caller_id_missing,
       "The selected telephony service has no outbound caller ID number.",
       details: %{"path" => path}
     )}
  end
end
