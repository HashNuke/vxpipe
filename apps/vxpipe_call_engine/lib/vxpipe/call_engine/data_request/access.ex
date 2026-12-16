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
    target = request.destination_flow_key

    if Enum.any?(Map.get(plan, :data_requests, %{}), fn {_, binding} ->
         protects?(binding.settings, {:transfer, target})
       end) do
      allowed?(
        request.incarnation_id,
        request.caller_participant_id,
        {request.connection_id, request.attachment},
        {:transfer, target}
      )
    else
      true
    end
  end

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
    case CallVariables.whereis(incarnation) do
      nil -> false
      server -> GenServer.call(server, {:data_access, caller, connection, action}, 1_000)
    end
  catch
    :exit, _ -> false
  end

  def authorize?(ledger, caller, connection, action) do
    guards = for {_, owner} <- ledger.owners, protects?(owner.binding.settings, action), do: owner

    caller == ledger.caller_id and not is_nil(connection) and connection == ledger.connection and
      guards != [] and
      Enum.all?(guards, fn owner ->
        grant?(owner.lifecycle.success, subject?(owner.subject, action))
      end)
  end

  @doc false
  def grant?(true, true), do: true
  def grant?(_, _), do: false

  defp protects?(settings, {:transfer, destination}),
    do: destination in settings.protected_transfers or "transfer" in settings.protected_tools

  defp protects?(settings, {:tool, name, _}), do: name in settings.protected_tools

  defp subject?(_, {:transfer, _}), do: true

  defp subject?(subject, {:tool, _, arguments}) do
    Enum.all?(arguments, fn {key, value} ->
      not is_nil(value) and Map.fetch(subject, key) == {:ok, [value]}
    end)
  end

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
