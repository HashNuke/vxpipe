defmodule Vxpipe.Gateway.Telephony.SIP.Asterisk do
  @moduledoc "Private, tenant-scoped SIP registrations."
  alias Vxpipe.Gateway.Telephony.LegRegistry
  alias Vxpipe.Gateway.Telephony.SIP.Asterisk.Server

  defp policy do
    :vxpipe_gateway
    |> Application.fetch_env!(Vxpipe.Gateway.Application)
    |> Keyword.get(:asterisk_servers, [])
    |> Server.parse!()
  end

  def allowed?(server, port), do: Map.has_key?(policy(), {server, port})

  def approved?(options) do
    with %{server: server, port: port} = account <- options[:revision],
         true <- account.tenant_key == options[:tenant] and account.id == options[:trunk],
         true <- account.username == options[:username] and account.service == options[:name],
         true <- account.id == options[:service].adapter_options[:sip_credential_id],
         {:ok, peer} <- Server.lookup(policy(), server, port) do
      Map.take(Map.new(options), Map.keys(peer)) == peer
    else
      _ -> false
    end
  end

  def track(config) do
    if config[:provider] == :asterisk do
      key = {__MODULE__, config[:tenant], config[:trunk]}

      case Registry.register(LegRegistry, key, :registering) do
        {:ok, _} -> {:ok, Process.monitor(config[:directory])}
        {:error, _} -> {:error, :already_registered}
      end
    else
      {:ok, nil}
    end
  end

  def untrack(tenant, id) do
    Registry.unregister(LegRegistry, {__MODULE__, tenant, id})
  end

  def update(config, status) do
    if config[:provider] == :asterisk do
      key = {__MODULE__, config[:tenant], config[:trunk]}
      Registry.update_value(LegRegistry, key, fn _ -> status end)
    end
  end

  def registration_status(tenant_key, id) do
    case Registry.lookup(LegRegistry, {__MODULE__, tenant_key, id}) do
      [{_, status}] -> status
      [] -> :unreachable
    end
  end
end
