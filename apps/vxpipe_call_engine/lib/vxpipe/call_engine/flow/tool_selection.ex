defmodule Vxpipe.CallEngine.Flow.ToolSelection do
  @moduledoc false

  alias Vxpipe.CallEngine.FlowValidation

  @enforce_keys [:name, :type, :tool, :conversation_mode]
  defstruct @enforce_keys ++ [:integration, :settings]

  @type t :: %__MODULE__{
          name: String.t(),
          type: :host | :mcp | :platform,
          tool: String.t(),
          conversation_mode: :blocking | :non_blocking,
          integration: nil | String.t(),
          settings: Vxpipe.CallEngine.Flow.DataRequest.t() | nil
        }

  def new(name, value, path) do
    code = :invalid_flow
    message = "The flow is invalid."

    with {:ok, name} <- FlowValidation.identifier(name, code, message, path),
         :ok <- reject_reserved(name, code, message, path),
         {:ok, input} <-
           FlowValidation.normalize_map(
             value,
             [:type, :tool, :integration, :conversation_mode, :settings],
             code,
             message,
             path
           ),
         {:ok, type_input} <- FlowValidation.fetch(input, :type, code, message, path),
         {:ok, type} <-
           FlowValidation.enum(
             type_input,
             [host: "host", mcp: "mcp", platform: "platform"],
             code,
             message,
             path ++ ["type"]
           ),
         {:ok, tool_input} <- FlowValidation.fetch(input, :tool, code, message, path),
         {:ok, tool} <-
           FlowValidation.identifier(tool_input, code, message, path ++ ["tool"]),
         {:ok, settings} <-
           Vxpipe.CallEngine.Flow.DataRequest.settings(name, type, tool, input, path),
         {:ok, conversation_mode} <- conversation_mode(type, tool, input, code, message, path),
         {:ok, integration} <- integration(type, input, code, message, path) do
      {:ok,
       %__MODULE__{
         name: name,
         type: type,
         tool: tool,
         conversation_mode: conversation_mode,
         integration: integration,
         settings: settings
       }}
    end
  end

  defp conversation_mode(:platform, tool, input, code, message, path)
       when tool in ["idle", "data_request"] do
    case Map.get(input, :conversation_mode, "non_blocking") do
      value when value in ["non_blocking", :non_blocking] ->
        {:ok, :non_blocking}

      _invalid ->
        FlowValidation.invalid(
          code,
          message,
          path ++ ["conversation_mode"],
          "#{tool} must remain non-blocking so new participant input can resume the conversation"
        )
    end
  end

  defp conversation_mode(_type, _tool, input, code, message, path) do
    FlowValidation.enum(
      Map.get(input, :conversation_mode, "blocking"),
      [blocking: "blocking", non_blocking: "non_blocking"],
      code,
      message,
      path ++ ["conversation_mode"]
    )
  end

  defp integration(:mcp, input, code, message, path) do
    with {:ok, value} <- FlowValidation.fetch(input, :integration, code, message, path) do
      FlowValidation.identifier(value, code, message, path ++ ["integration"])
    end
  end

  defp integration(type, input, code, message, path) when type in [:host, :platform] do
    if Map.has_key?(input, :integration) do
      FlowValidation.invalid(
        code,
        message,
        path ++ ["integration"],
        "is only supported for MCP tools"
      )
    else
      {:ok, nil}
    end
  end

  defp reject_reserved(name, code, message, path)
       when name in ["transfer", "read_variables", "update_variables", "update_variable"] do
    FlowValidation.invalid(code, message, path, "collides with a platform tool name")
  end

  defp reject_reserved(_name, _code, _message, _path), do: :ok
end
