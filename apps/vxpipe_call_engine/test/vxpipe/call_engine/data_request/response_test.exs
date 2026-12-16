defmodule Vxpipe.CallEngine.DataRequest.ResponseTest do
  use ExUnit.Case, async: true
  import Vxpipe.CallEngine.DataRequestFixture
  alias Vxpipe.CallEngine
  alias Vxpipe.CallEngine.CallVariables

  test "a read-only lookup returns the reserved digest and receipt only for a live caller" do
    {writer, context, pin} = data_room()
    {:dispatch, attempt} = CallVariables.request_data(writer, context)
    id = attempt.id
    assert {:ok, target} = CallEngine.data_request_target(pin, id)
    values = %{"customer" => %{"found" => false}}

    assert {:ok, receipt} = CallVariables.patch(writer, callback(attempt, pin), id, values)
    digest = :crypto.hash(:sha256, :erlang.term_to_binary(values, [:deterministic]))
    assert {:ok, ^target, {^digest, ^receipt}} = CallEngine.data_request_target(pin, id)
    assert {:ok, ^digest} = CallEngine.external_variable_digest(values)

    assert :ok =
             CallVariables.caller_connection(
               writer,
               context.source_participant_id,
               :detach,
               context.connection_id,
               context.attachment
             )

    assert {:error, :expired} = CallEngine.data_request_target(pin, id)
  end
end
