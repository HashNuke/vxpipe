defmodule Vxpipe.Gateway.Telephony.SIP.Incoming do
  @moduledoc false

  alias Vxpipe.CallEngine.Telephony.Event
  alias Vxpipe.Gateway.Telephony.{CallIngress, IngressHandler, LegRegistry}
  alias Vxpipe.Gateway.Telephony.SIP.SDP

  @derive {Inspect, only: []}
  defstruct [:invitation, :peer, :from, :to, :deadline]

  def new(config, invitation, admission) do
    with {:ok, to} <- destination(config, admission),
         true <- to in config.numbers,
         %Sipper.Address{uri: %Sipper.URI{user: from}} <-
           Sipper.Address.parse(admission.reported_from),
         {"application/sdp", body} <- admission.offer,
         {:ok, peer} <-
           SDP.negotiate(
             body,
             config.remote_media_ips,
             config.remote_media_ports,
             Map.get(config, :media, :loopback)
           ) do
      {:ok,
       %__MODULE__{
         invitation: invitation,
         deadline: admission.deadline,
         peer: peer,
         from: caller(config, from),
         to: to
       }}
    else
      _ -> {:error, :unsupported_invitation}
    end
  end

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
           Registry.register(LegRegistry, key(config.service.adapter_options, attempt), nil) do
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
