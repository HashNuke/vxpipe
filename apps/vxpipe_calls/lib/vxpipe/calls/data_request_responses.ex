defmodule Vxpipe.Calls.DataRequestResponses do
  @moduledoc """
  Reconciles an authenticated, registered callback against its live writer.
  The room reserves a result first. A lost database acknowledgement can retry
  the reservation without submitting another patch.
  """
  alias Vxpipe.Calls.DataDestinations

  def submit(request, pin, id, values, options) do
    writer = Keyword.get(options, :variable_writer, Vxpipe.CallEngine)

    with {:ok, digest} <- Vxpipe.CallEngine.external_variable_digest(values),
         {:ok, reserved} <- lookup(writer.data_request_target(pin, id), request.target),
         {:ok, action} <- resolve(request.digest, reserved, digest) do
      case action do
        :apply ->
          auth = Map.merge(request.target, %{source: :data_request, destination: pin})

          with {:ok, %{request_id: ^id} = receipt} <- writer.patch_variables(auth, id, values) do
            persist(options, pin, digest, receipt)
          else
            {:error, _} = error -> error
            _ -> {:error, :unavailable}
          end

        {:replay, receipt} when receipt === request.receipt ->
          {:ok, receipt}

        {:replay, receipt} ->
          persist(options, pin, digest, receipt)
      end
    end
  end

  defp lookup({:ok, target}, target), do: {:ok, nil}
  defp lookup({:ok, target, reserved}, target), do: {:ok, reserved}
  defp lookup({:error, reason}, _) when reason in [:expired, :forbidden], do: {:error, reason}
  defp lookup(_, _), do: {:error, :unavailable}

  @doc false
  def resolve(stored, _, digest) when stored != nil and stored != digest, do: {:error, :conflict}
  def resolve(nil, nil, _), do: {:ok, :apply}
  def resolve(_, nil, _), do: {:error, :unavailable}
  def resolve(_, {digest, receipt}, digest), do: {:ok, {:replay, receipt}}
  def resolve(_, _, _), do: {:error, :conflict}

  defp persist(options, pin, digest, receipt) do
    case DataDestinations.record(options, pin, digest, receipt) do
      {:ok, _} = result -> result
      {:error, :conflict} = conflict -> conflict
      _ -> {:error, :unavailable}
    end
  end
end
