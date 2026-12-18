defmodule Vxpipe.Gateway.Telephony.SIP.Incoming do
  @moduledoc false

  alias Vxpipe.CallEngine.Telephony.Event
  alias Vxpipe.Gateway.Telephony.{CallIngress, IngressHandler, LegRegistry}
  alias Vxpipe.Gateway.Telephony.SIP.SDP

  @derive {Inspect, only: []}
  defstruct [:invitation, :peer, :from, :to, :deadline, :diagnostic]

  def new(config, invitation, admission) do
    with {:ok, to} <- destination(config, admission),
         true <- to in config.numbers,
         %Sipper.Address{uri: %Sipper.URI{user: from}, display_name: display} <-
           Sipper.Address.parse(admission.reported_from),
         {:ok, diagnostic} <- diagnostic(config, from, display),
         {"application/sdp", body} <- admission.offer,
         {:ok, peer} <-
           SDP.negotiate(
             body,
             config.remote_media_ips,
             config.remote_media_ports,
             Map.get(config, :media, :loopback),
             :offer,
             Vxpipe.Gateway.Telephony.SIP.G722.capabilities(config)
           ) do
      {:ok,
       %__MODULE__{
         invitation: invitation,
         deadline: admission.deadline,
         diagnostic: diagnostic,
         peer: peer,
         from: caller(config, from),
         to: to
       }}
    else
      _ -> {:error, :unsupported_invitation}
    end
  end

  # The private PBX overwrites the display name for each authenticated
  # endpoint. The reservation is checked by CallAdmission before claiming.
  defp diagnostic(%{provider: :asterisk} = config, from, display) do
    reserved = Map.get(config, :diagnostic_caller)
    name = String.trim(display || "", "\"")

    case {reserved_caller?(reserved, from), name} do
      {true, "vxdiag-" <> nonce} ->
        if Regex.match?(~r/\A[a-f0-9]{32}\z/, nonce), do: {:ok, {:ok, nonce}}, else: :error

      {true, _} ->
        :error

      {_, "vxdiag-" <> _} ->
        :error

      _ ->
        {:ok, :ordinary}
    end
  end

  defp diagnostic(_, _, _), do: {:ok, :ordinary}

  @doc false
  def reserved_caller?(id, id) when is_binary(id), do: true
  def reserved_caller?(_, _), do: false

  def diagnostic_nonce(
        %{provider: :asterisk, scope: {:tenant, tenant}, provider_connection_id: id} = identity,
        %{
          provider: :asterisk,
          provider_connection_id: id,
          connection_type: "sip",
          remote_attempt_id: attempt
        }
      ) do
    options = [
      tenant: tenant,
      service: identity.service_id,
      trunk: id,
      sip_credential_id: id,
      peer_key: identity.ingress_key
    ]

    case Registry.lookup(LegRegistry, key(options, attempt)) do
      [{_, status}] -> status
      [] -> {:error, :unknown_sip_invitation}
    end
  end

  def diagnostic_nonce(%{provider: :asterisk}, _), do: {:error, :unknown_sip_invitation}
  def diagnostic_nonce(_, _), do: :ordinary

  defp caller(%{provider: :asterisk}, from) when is_binary(from),
    do:
      if(Regex.match?(~r/\A(?:[0-9]{1,32}|\+[1-9][0-9]{1,14})\z/, from),
        do: from,
        else: "anonymous"
      )

  defp caller(_, from), do: from || "anonymous"

  defp destination(
         %{provider: :asterisk, transport: :tls, domain: domain, username: login, numbers: [to]},
         %{transport: :tls, verified_identity: domain} = admission
       ) do
    case Sipper.URI.parse(admission.target) do
      %Sipper.URI{user: ^login} -> {:ok, to}
      _ -> :error
    end
  end

  defp destination(%{provider: :asterisk}, _), do: :error

  defp destination(
         %{transport: :tls, domain: domain, username: login},
         %{transport: :tls, verified_identity: domain} = admission
       ) do
    with %Sipper.URI{user: target} <- Sipper.URI.parse(admission.target),
         %Sipper.Address{uri: %Sipper.URI{user: did}} <-
           Sipper.Address.parse(admission.reported_to),
         true <- target in [login, did] do
      {:ok, did}
    else
      _ -> :error
    end
  end

  defp destination(%{transport: :tls}, _), do: :error

  defp destination(_, admission) do
    case Sipper.URI.parse(admission.target) do
      %Sipper.URI{user: to} -> {:ok, to}
      _ -> :error
    end
  end

  def admit(config, incoming, attempt) do
    owner = self()
    handler = Map.get(config, :ingress, {CallIngress, []})

    event = %Event{
      kind: :incoming,
      provider: config.service.identity.provider,
      provider_call_control_id: nil,
      provider_connection_id: config.service.identity.provider_connection_id,
      remote_attempt_id: attempt,
      connection_type: "sip",
      occurred_at: DateTime.utc_now(),
      occurred_at_provenance: :locally_measured,
      from: incoming.from,
      to: incoming.to
    }

    with {:ok, _} <-
           Registry.register(
             LegRegistry,
             key(config.service.adapter_options, attempt),
             incoming.diagnostic
           ) do
      Task.Supervisor.start_child(Vxpipe.Gateway.AdmissionTaskSupervisor, fn ->
        case IngressHandler.dispatch(handler, config.service, event) do
          :ok -> :ok
          {:ok, _} -> :ok
          _ -> send(owner, {:admission_failed, attempt})
        end
      end)
    end
  end

  def request(options, leg, action) do
    case Registry.lookup(LegRegistry, key(options, leg.remote_attempt_id)) do
      [{owner, _}] -> GenServer.call(owner, action, 2000)
      [] -> {:error, :unknown_sip_invitation}
    end
  catch
    :exit, _ -> {:error, :unknown_sip_invitation}
  end

  defp key(options, attempt),
    do:
      {__MODULE__, options[:tenant], options[:service], options[:trunk],
       options[:sip_credential_id], options[:peer_key], attempt}
end
