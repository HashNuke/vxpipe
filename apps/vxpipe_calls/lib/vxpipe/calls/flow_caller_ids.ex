defmodule Vxpipe.Calls.FlowCallerIds do
  @moduledoc false

  alias Vxpipe.CallEngine.Error
  alias Vxpipe.Calls.{FlowCredentials, TelephonyServices}

  @reasons %{
    caller_id_required: "Choose a caller ID for this connection.",
    caller_id_invalid: "Enter a full E.164 caller ID number.",
    caller_id_incoming_unavailable:
      "Choose a number on this service. The incoming number is unavailable here.",
    caller_id_not_in_inventory:
      "The selected number is absent from this service's voice inventory."
  }

  @codes [:phone_entry_loop | Map.keys(@reasons)]
  @public_codes Enum.map(@codes, &Atom.to_string/1)
  def codes, do: @codes
  def stored_issue?(%{"code" => code}), do: code in @public_codes
  def stored_issue?(_), do: false

  def check(flow_definition, tenant, options) do
    staff =
      for {key,
           %{
             kind: :human,
             connection: %{admission: :transfer, mode: :dial, service: name} = connection
           }} <-
            Enum.sort(flow_definition.participants),
          is_binary(name),
          do: {key, connection}

    incoming = incoming_connection(flow_definition)

    with {:ok, snapshots} <- snapshots(staff, incoming, flow_definition.entry_caller, tenant, options),
         {:ok, loops} <- entry_loops(flow_definition, staff, tenant, options),
         choices =
           Enum.map(staff, fn {key, connection} ->
             {key, connection.service,
              choice(connection.caller_id, connection.service, incoming, snapshots)}
           end),
         {:ok, inventory} <- inventory(choices, snapshots, options) do
      issues =
        for {key, service, choice} <- choices,
            code = issue_code(choice, service, inventory),
            do: issue(key, code)

      refs =
        Map.new(snapshots, fn {name, snapshot} ->
          {name, TelephonyServices.reference(snapshot.service)}
        end)

      {:ok, loops ++ issues, refs}
    end
  end

  defp entry_loops(%{phone_handler: %{fallback: backup}} = flow_definition, staff, tenant, options) do
    targets =
      for {key, %{sip_credential_id: id, number: number}} <- staff,
          key in [flow_definition.entry_receiver, backup],
          is_binary(id),
          do: {key, id, number}

    case targets do
      [] ->
        {:ok, []}

      [{first, _, _} | _] ->
        case Vxpipe.Calls.SIPAccounts.list(tenant, options) do
          {:ok, accounts} ->
            issues =
              for {key, id, number} <- targets,
                  account <- accounts,
                  self_dial?(id, number, account.id, account.extension),
                  do: loop_issue(key)

            {:ok, issues}

          _ ->
            FlowCredentials.unavailable(["participants", first, "connection", "service"])
        end
    end
  end

  defp entry_loops(_, _, _, _), do: {:ok, []}

  @doc false
  def self_dial?(id, number, account, extension),
    do: is_binary(extension) and extension != "" and id == account and number == extension

  defp loop_issue(key) do
    reason = "Choose a staff extension other than the PBX account's own extension."

    Error.new(:phone_entry_loop, reason,
      details: %{"path" => ["participants", key, "connection", "number"], "reason" => reason}
    )
  end

  def prepare(flow_definition, tenant, options) do
    case check(flow_definition, tenant, options) do
      {:ok, [], references} -> {:ok, references}
      {:ok, [issue | _], _} -> {:error, issue}
      error -> error
    end
  end

  def verify_plan(plan, references) do
    Enum.reduce_while(plan.participants, :ok, fn
      {key, %{connection: %{service: service}, telephony_service: pinned}}, :ok
      when is_map_key(references, service) ->
        if pinned == Map.fetch!(references, service),
          do: {:cont, :ok},
          else:
            {:halt, FlowCredentials.unavailable(["participants", key, "connection", "service"])}

      _, :ok ->
        {:cont, :ok}
    end)
  end

  defp incoming_connection(%{direction: :incoming} = flow_definition) do
    case Map.fetch!(flow_definition.participants, flow_definition.entry_caller).connection do
      %{mode: :receive, admission: :start_call, service: name, number: number} = connection
      when is_binary(name) and is_binary(number) ->
        connection

      _ ->
        nil
    end
  end

  defp incoming_connection(_), do: nil

  defp snapshots(staff, incoming, caller, tenant, options) do
    names = for {key, connection} <- staff, do: {connection.service, key}
    uses_incoming? = Enum.any?(staff, fn {_, c} -> c.caller_id == %{type: :incoming_number} end)
    names = if incoming && uses_incoming?, do: [{incoming.service, caller} | names], else: names

    names
    |> Enum.uniq_by(&elem(&1, 0))
    |> Enum.reduce_while({:ok, %{}}, fn {name, key}, {:ok, acc} ->
      case FlowCredentials.authorized_snapshot(
             tenant,
             name,
             ["participants", key, "connection", "service"],
             options
           ) do
        {:ok, snapshot} -> {:cont, {:ok, Map.put(acc, name, snapshot)}}
        error -> {:halt, error}
      end
    end)
  end

  defp choice(nil, service, _, snapshots) do
    if Map.fetch!(snapshots, service).service.provider == "asterisk",
      do: nil,
      else: :caller_id_required
  end

  defp choice(%{type: :number, number: number}, _, _, _) do
    if Regex.match?(~r/\A\+[1-9][0-9]{1,14}\z/, number),
      do: {:number, number},
      else: :caller_id_invalid
  end

  defp choice(%{type: :incoming_number}, service, %{service: origin, number: number}, snapshots) do
    if snapshots[origin].service.id == snapshots[service].service.id,
      do: {:number, number},
      else: :caller_id_incoming_unavailable
  end

  defp choice(%{type: :incoming_number}, _, _, _), do: :caller_id_incoming_unavailable

  defp inventory(choices, snapshots, options) do
    reader =
      Keyword.get(options, :number_reader, Application.get_env(:vxpipe_calls, :number_reader))

    pairs = for {_, service, {:number, number}} <- choices, uniq: true, do: {service, number}

    Enum.reduce_while(pairs, {:ok, %{}}, fn {service, number} = pair, {:ok, acc} ->
      case member?(reader, Map.fetch!(snapshots, service), number, nil, MapSet.new()) do
        {:ok, present?} ->
          {:cont, {:ok, Map.put(acc, pair, present?)}}

        :unavailable ->
          {:halt,
           {:error,
            Error.new(:phone_numbers_unavailable, "The service's voice inventory is unavailable.",
              retryable: true
            )}}
      end
    end)
  end

  defp member?(reader, snapshot, number, page, seen) do
    case read(reader, snapshot, %{search: number, page: page}) do
      {:ok, %{numbers: rows, next_page: next}} when is_list(rows) ->
        cond do
          not Enum.all?(rows, &match?(%{number: n} when is_binary(n), &1)) ->
            :unavailable

          Enum.any?(rows, &(&1.number == number)) ->
            {:ok, true}

          is_nil(next) ->
            {:ok, false}

          not is_binary(next) or byte_size(next) not in 1..256 or MapSet.member?(seen, next) ->
            :unavailable

          true ->
            member?(reader, snapshot, number, next, MapSet.put(seen, next))
        end

      _ ->
        :unavailable
    end
  end

  defp read(reader, snapshot, query) when is_function(reader, 2), do: reader.(snapshot, query)
  defp read({module, function}, snapshot, query), do: apply(module, function, [snapshot, query])
  defp read(_, _, _), do: :unavailable

  defp issue_code({:number, number}, service, inventory) do
    unless Map.fetch!(inventory, {service, number}), do: :caller_id_not_in_inventory
  end

  defp issue_code(code, _, _), do: code

  defp issue(key, code) do
    reason = Map.fetch!(@reasons, code)

    Error.new(code, reason,
      details: %{"path" => ["participants", key, "connection", "caller_id"], "reason" => reason}
    )
  end
end
