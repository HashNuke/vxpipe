defmodule Vxpipe.CallEngine.TestDataRequestAccount do
  @moduledoc false
  @behaviour Vxpipe.CallEngine.Tool

  alias Vxpipe.CallEngine.Tool.Definition

  def settings, do: %{protected_tools: ["account"], evidence_sections: ["crm"]}
  def binding, do: %{"account" => %{type: "host", tool: "account"}}
  def registry, do: %{"account" => __MODULE__}

  def observe(room) do
    {:ok, _} = Registry.register(Vxpipe.CallEngine.RoomRegistry, {__MODULE__, room.room_id}, nil)
  end

  @impl true
  def definition do
    %Definition{
      name: "account",
      description: "Perform a protected action for one account.",
      parameters: %{
        "type" => "object",
        "properties" => %{"reference" => %{"type" => "string"}},
        "required" => ["reference"],
        "additionalProperties" => false
      }
    }
  end

  @impl true
  def execute(%{"reference" => reference}, context) do
    [{observer, _}] =
      Registry.lookup(Vxpipe.CallEngine.RoomRegistry, {__MODULE__, context.room_id})

    send(observer, {:acted, reference, context.activation_id})
    {:ok, %{"done" => true}}
  end

  def invalidate(ctx) do
    api =
      ctx.principal
      |> Map.take([:tenant_id, :call_id, :room_id, :incarnation_id])
      |> Map.merge(%{source: :api, principal_id: "writer", outputs: %{"crm" => ["reference"]}})

    Vxpipe.CallEngine.patch_variables(api, "edit", %{"crm" => %{"reference" => "OTHER"}})
  end
end
