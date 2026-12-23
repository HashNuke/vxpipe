defmodule Vxpipe.CallEngine.Flow.ConnectionIntent do
  @moduledoc false

  alias Vxpipe.CallEngine.Flow.NumberFromVariable
  alias Vxpipe.CallEngine.FlowValidation
  alias Vxpipe.CallEngine.Telephony.AsteriskAccount

  @phone_number ~r/\A\+[1-9][0-9]{1,14}\z/

  @enforce_keys [:service, :mode, :admission]
  defstruct @enforce_keys ++
              [
                connection_type: nil,
                sip_credential_id: nil,
                number: nil,
                ring_timeout_ms: nil,
                number_from_variable: nil,
                caller_id: nil
              ]

  @type t :: %__MODULE__{
          service: :web | String.t(),
          connection_type: nil | String.t(),
          sip_credential_id: nil | String.t(),
          mode: :receive | :dial,
          admission: :start_call | :transfer,
          number: nil | String.t(),
          ring_timeout_ms: pos_integer() | nil,
          number_from_variable: nil | NumberFromVariable.t(),
          caller_id: nil | %{type: :incoming_number} | %{type: :number, number: String.t()}
        }

  def new(value, path, options \\ []) do
    code = :invalid_flow
    message = "The flow is invalid."

    with {:ok, input} <-
           FlowValidation.normalize_map(
             value,
             [
               :service,
               :connection_type,
               :sip_credential_id,
               :mode,
               :admission,
               :number,
               :ring_timeout_ms,
               :number_from_variable,
               :caller_id
             ],
             code,
             message,
             path
           ),
         {:ok, service_input} <-
           FlowValidation.fetch(input, :service, code, message, path),
         {:ok, service} <- service(service_input, code, message, path),
         {:ok, type} <- connection_type(input, service, code, message, path),
         {:ok, login} <- sip_login(input, service, code, message, path),
         {:ok, mode_input} <- FlowValidation.fetch(input, :mode, code, message, path),
         {:ok, mode} <-
           FlowValidation.enum(
             mode_input,
             [receive: "receive", dial: "dial"],
             code,
             message,
             path ++ ["mode"]
           ),
         {:ok, admission} <- admission(input, mode, code, message, path, options),
         {:ok, timeout} <- ring_time(input, mode, admission, path, code, message),
         {:ok, number, number_from_variable} <-
           destination(input, service, mode, code, message, path, options),
         {:ok, caller_id} <- caller_id(input, mode, code, message, path ++ ["caller_id"], options) do
      {:ok,
       %__MODULE__{
         service: service,
         connection_type: if(login, do: "sip", else: type),
         sip_credential_id: login,
         mode: mode,
         admission: admission,
         ring_timeout_ms: timeout,
         number: number,
         number_from_variable: number_from_variable,
         caller_id: caller_id
       }}
    end
  end

  defp ring_time(%{ring_timeout_ms: ms}, :dial, :transfer, _, _, _)
       when is_integer(ms) and ms in 5000..60000 and rem(ms, 1000) == 0, do: {:ok, ms}

  defp ring_time(%{ring_timeout_ms: _}, _, _, path, code, message),
    do:
      FlowValidation.invalid(
        code,
        message,
        path ++ ["ring_timeout_ms"],
        "Only staff phones accept a ring time of 5 to 60 whole seconds."
      )

  defp ring_time(_, _, _, _, _, _), do: {:ok, nil}

  @doc "An explicit Flow transport constraint must match the resolved service."
  @spec accepts_type?(nil | String.t(), String.t()) :: boolean()
  def accepts_type?(required, actual), do: required === nil or required === actual

  @doc false
  @spec matches_login?(String.t() | nil, String.t() | nil) :: boolean()
  def matches_login?(selected, bound), do: selected === bound

  @login_id ~r/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/
  defp sip_login(input, service, code, message, path) do
    case Map.fetch(input, :sip_credential_id) do
      :error ->
        {:ok, nil}

      {:ok, id} ->
        if is_binary(service) and is_binary(id) and Regex.match?(@login_id, id),
          do: {:ok, id},
          else:
            FlowValidation.invalid(
              code,
              message,
              path ++ ["sip_credential_id"],
              "must identify a saved SIP login on a telephone service"
            )
    end
  end

  defp connection_type(input, service, code, message, path) do
    case Map.fetch(input, :connection_type) do
      :error ->
        {:ok, nil}

      {:ok, "sip"} when is_binary(service) ->
        {:ok, "sip"}

      _ ->
        FlowValidation.invalid(
          code,
          message,
          path ++ ["connection_type"],
          "must be sip on a telephone service"
        )
    end
  end

  defp service("web", _code, _message, _path), do: {:ok, :web}

  defp service(value, code, message, path) do
    FlowValidation.identifier(value, code, message, path ++ ["service"])
  end

  defp admission(input, :dial, code, message, path, options) do
    expected = if Keyword.get(options, :outgoing_callee?, false), do: :start_call, else: :transfer

    case Map.fetch(input, :admission) do
      :error ->
        {:ok, expected}

      {:ok, value} ->
        FlowValidation.enum(
          value,
          [{expected, Atom.to_string(expected)}],
          code,
          message,
          path ++ ["admission"]
        )
    end
  end

  defp admission(input, :receive, code, message, path, _options) do
    with {:ok, value} <- FlowValidation.fetch(input, :admission, code, message, path) do
      FlowValidation.enum(
        value,
        [start_call: "start_call", transfer: "transfer"],
        code,
        message,
        path ++ ["admission"]
      )
    end
  end

  defp destination(input, service, mode, code, message, path, options) do
    case AsteriskAccount.id(service) do
      nil -> ordinary_destination(input, service, mode, code, message, path, options)
      id -> pbx_destination(input, id, mode, code, message, path, options)
    end
  end

  defp pbx_destination(input, id, mode, code, message, path, options) do
    if AsteriskAccount.destination?(
         input,
         id,
         mode,
         Keyword.get(options, :outgoing_callee?, false)
       ) do
      {:ok, Map.get(input, :number), nil}
    else
      FlowValidation.invalid(
        code,
        message,
        path,
        "select a saved SIP account and supply an extension only for a transfer"
      )
    end
  end

  # An outgoing callee's number is fixed here or supplied by the outgoing call request's
  # `to`; a call variable never selects whom Vxpipe dials first.
  defp ordinary_destination(input, service, :dial, code, message, path, options)
       when is_binary(service) do
    if Keyword.get(options, :outgoing_callee?, false) do
      callee_destination(input, code, message, path)
    else
      destination(input, service, :dial, code, message, path)
    end
  end

  defp ordinary_destination(input, service, mode, code, message, path, _options),
    do: destination(input, service, mode, code, message, path)

  defp callee_destination(input, code, message, path) do
    cond do
      Map.has_key?(input, :number_from_variable) ->
        FlowValidation.invalid(
          code,
          message,
          path ++ ["number_from_variable"],
          "is not supported for an outgoing callee; use number or the request's to"
        )

      Map.has_key?(input, :number) ->
        with {:ok, number} <- phone_number(input.number, code, message, path ++ ["number"]) do
          {:ok, number, nil}
        end

      true ->
        {:ok, nil, nil}
    end
  end

  defp destination(input, :web, :receive, code, message, path) do
    case Enum.find([:number, :number_from_variable], &Map.has_key?(input, &1)) do
      nil ->
        {:ok, nil, nil}

      field ->
        FlowValidation.invalid(
          code,
          message,
          path ++ [Atom.to_string(field)],
          "is not supported for web connections"
        )
    end
  end

  defp destination(_input, :web, :dial, code, message, path) do
    FlowValidation.invalid(
      code,
      message,
      path ++ ["mode"],
      "dial mode requires a configured telephony service"
    )
  end

  defp destination(input, _service, :receive, code, message, path) do
    if Map.has_key?(input, :number_from_variable) do
      FlowValidation.invalid(
        code,
        message,
        path ++ ["number_from_variable"],
        "is only supported for dial mode"
      )
    else
      with {:ok, number_input} <- FlowValidation.fetch(input, :number, code, message, path),
           {:ok, number} <- phone_number(number_input, code, message, path ++ ["number"]) do
        {:ok, number, nil}
      end
    end
  end

  defp destination(input, _service, :dial, code, message, path) do
    case {Map.fetch(input, :number), Map.fetch(input, :number_from_variable)} do
      {{:ok, _number}, {:ok, _source}} ->
        FlowValidation.invalid(
          code,
          message,
          path ++ ["number_from_variable"],
          "must not be combined with number"
        )

      {:error, :error} ->
        FlowValidation.invalid(
          code,
          message,
          path ++ ["number"],
          "or number_from_variable is required for dial mode"
        )

      {{:ok, number_input}, :error} ->
        with {:ok, number} <- phone_number(number_input, code, message, path ++ ["number"]) do
          {:ok, number, nil}
        end

      {:error, {:ok, source_input}} ->
        with {:ok, source} <-
               NumberFromVariable.new(source_input, path ++ ["number_from_variable"]) do
          {:ok, nil, source}
        end
    end
  end

  defp caller_id(input, mode, code, message, path, options) do
    case Map.fetch(input, :caller_id) do
      :error ->
        {:ok, nil}

      {:ok, _value} when mode == :receive ->
        FlowValidation.invalid(code, message, path, "is not supported for receive connections")

      {:ok, value} ->
        if Keyword.get(options, :outgoing_callee?, false),
          do:
            FlowValidation.invalid(
              code,
              message,
              path,
              "is not supported for the initial outgoing callee"
            ),
          else: parse_caller_id(value, code, message, path)
    end
  end

  defp parse_caller_id(value, code, message, path) do
    with {:ok, input} <-
           FlowValidation.normalize_map(value, [:type, :number], code, message, path),
         {:ok, type} <- FlowValidation.fetch(input, :type, code, message, path),
         {:ok, type} <-
           FlowValidation.enum(
             type,
             [incoming_number: "incoming_number", number: "number"],
             code,
             message,
             path ++ ["type"]
           ) do
      case {type, Map.fetch(input, :number)} do
        {:incoming_number, :error} ->
          {:ok, %{type: :incoming_number}}

        {:incoming_number, _} ->
          FlowValidation.invalid(
            code,
            message,
            path ++ ["number"],
            "must not be combined with type incoming_number"
          )

        {:number, {:ok, number}} when is_binary(number) ->
          {:ok, %{type: :number, number: number}}

        {:number, _} ->
          FlowValidation.invalid(code, message, path ++ ["number"], "must be a string")
      end
    end
  end

  defp phone_number(value, code, message, path) when is_binary(value) do
    if Regex.match?(@phone_number, value) do
      {:ok, value}
    else
      FlowValidation.invalid(code, message, path, "must be an E.164 telephone number")
    end
  end

  defp phone_number(_value, code, message, path) do
    FlowValidation.invalid(code, message, path, "must be an E.164 telephone number")
  end
end
