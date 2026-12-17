defmodule Vxpipe.CallEngine.DataRequest.Access do
  @moduledoc "Checks room-owned decisions at each protected action boundary."
  alias Vxpipe.CallEngine.CallVariables

  # Entry and keypad events carry a participant ID only. Never infer a
  # protected transfer's authority by choosing among concurrent attachments.
  def caller_attachment(connections, caller) do
    case for(
           {_, %{participant_id: ^caller} = conn} <- connections,
           do: Map.get(conn, :attachment)
         ) do
      [attachment] -> attachment
      _ -> nil
    end
  end

  def transfer?(plan, request) do
    action = {:transfer, request.source_flow_key, request.destination_flow_key}

    if Enum.any?(Map.get(plan, :data_requests, %{}), fn {key, binding} ->
         protects?(key, binding.settings, action)
       end) do
      allowed?(
        request.incarnation_id,
        request.caller_participant_id,
        {request.connection_id, request.attachment},
        action
      )
    else
      true
    end
  end

  # Standalone speech activations have no room plan or request bindings.
  def protected_tools(nil), do: []

  def protected_tools(plan) do
    for {_, binding} <- Map.get(plan, :data_requests, %{}),
        tool <- binding.settings.protected_tools,
        uniq: true,
        do: tool
  end

  def bind(descriptors, names) do
    Enum.map(descriptors, fn descriptor ->
      if descriptor.name in names and descriptor.name != "transfer",
        do: put_in(descriptor.binding.protected?, true),
        else: descriptor
    end)
  end

  def allowed?(incarnation, caller, connection, action) do
    command = {:data_access, caller, connection, action}

    with server when is_pid(server) <- CallVariables.whereis(incarnation),
         {:check, source, requests} = proof <- GenServer.call(server, command, 1_000),
         :ok <- Vxpipe.CallEngine.DataRequest.Destination.check(source, requests, server) do
      unchanged?(proof, GenServer.call(server, command, 1_000))
    else
      _ -> false
    end
  catch
    :exit, _ -> false
  end

  @doc false
  def unchanged?(before, after_check), do: before === after_check

  def authorization(ledger, caller, connection, action) do
    guards =
      for {_, owner} <- ledger.owners,
          protects?(owner.participant_key, owner.binding.settings, action),
          do: owner

    current =
      caller == ledger.caller_id and not is_nil(connection) and connection == ledger.connection

    approved =
      guards != [] and
        Enum.all?(guards, fn owner ->
          grant?(owner.lifecycle.success, subject?(owner.subject, action))
        end)

    if current and approved do
      {:check, ledger.source, Enum.map(guards, &{&1.lifecycle.id, &1.binding.destination})}
    else
      :forbidden
    end
  end

  @doc false
  def grant?(true, true), do: true
  def grant?(_, _), do: false

  defp protects?(key, settings, {:transfer, source, destination}) do
    selected =
      destination in settings.protected_transfers or "transfer" in settings.protected_tools

    protects_route?(key, source, selected)
  end

  defp protects?(_, settings, {:tool, name, _}), do: name in settings.protected_tools

  @doc false
  def protects_route?(key, source, selected), do: key == source and selected

  defp subject?(_, {:transfer, _, _}), do: true

  defp subject?(subject, {:tool, _, arguments}) do
    Enum.all?(arguments, fn {key, value} ->
      argument?(Map.get(subject, key), value)
    end)
  end

  @doc false
  def argument?(values, value), do: not is_nil(value) and values === [value]

  # No model-selected account identifiers. Only unambiguous exact fields
  # of the authenticated response can be forwarded as protected arguments.
  def subject(values, field) do
    for {section, patch} <- values,
        {key, value} <- patch,
        field != %{section: section, variable: key},
        reduce: %{} do
      acc -> Map.update(acc, key, [value], &[value | &1])
    end
  end
end
