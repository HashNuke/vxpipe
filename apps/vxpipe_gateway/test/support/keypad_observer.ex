defmodule Vxpipe.Gateway.TestKeypadObserver do
  @moduledoc false

  def install(plan) do
    [{authority, _}] =
      Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})

    observer = self()

    :sys.install(
      authority,
      {make_ref(),
       fn
         state, {:in, {:"$gen_call", _, {:keypad_input, command}}}, _ ->
           send(observer, {:keypad_input, command})
           state

         state, _, _ ->
           state
       end, nil}
    )
  end
end
