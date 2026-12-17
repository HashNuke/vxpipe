defmodule Vxpipe.Examples.DataRequestReceiver do
  @moduledoc """
  Loopback example for one tenant and destination. Use one fresh deduplication
  store per destination. In production, persist the job before acknowledging
  the webhook. This example deliberately calls back before acknowledging it.
  """
  @behaviour Plug
  import Plug.Conn

  @enforce_keys [:tenant, :endpoint_id, :credentials, :origin, :seen]
  defstruct @enforce_keys

  @request_id ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/
  @response %{
    "variables" => %{
      "crm_info" => %{"acquired" => true, "customer_id" => "C42"},
      "customer" => %{"name" => "Sam", "tier" => "gold", "marketing_opt_in" => false}
    }
  }

  @impl true
  def init(%__MODULE__{} = config), do: config

  def init(options) do
    origin = Keyword.fetch!(options, :origin)

    with {:ok,
          %URI{scheme: scheme, host: host, userinfo: nil, query: nil, fragment: nil, path: path}}
         when host not in [nil, ""] and path in [nil, "", "/"] <- URI.new(origin),
         true <- scheme == "https" or (scheme == "http" and host == "127.0.0.1") do
      # The standalone script loads after protocol consolidation. Keep secrets
      # out of supervisor reports even when Inspect derivation is unavailable.
      endpoint_id = Keyword.fetch!(options, :endpoint_id)
      keys = Enum.map(Keyword.fetch!(options, :public_keys), &decode_key/1)

      unless Regex.match?(@request_id, endpoint_id) and length(keys) in 1..2,
        do: raise(ArgumentError, "expected endpoint ID and one or two tenant public keys")

      %__MODULE__{
        tenant: Keyword.fetch!(options, :tenant),
        endpoint_id: endpoint_id,
        credentials: fn -> keys end,
        origin: String.trim_trailing(origin, "/"),
        seen: Keyword.fetch!(options, :seen)
      }
    else
      _ -> raise ArgumentError, "use the Vxpipe HTTPS origin or a loopback test server"
    end
  end

  defp decode_key("whpk_" <> encoded) do
    case Base.decode64(encoded) do
      {:ok, <<key::binary-size(32)>>} -> key
      _ -> raise ArgumentError, "invalid webhook public key"
    end
  end

  defp decode_key(_), do: raise(ArgumentError, "invalid webhook public key")

  @impl true
  def call(%{method: "POST", request_path: "/crm"} = conn, config) do
    case read_body(conn, length: 262_144, read_timeout: 3_000) do
      {:ok, body, conn} when byte_size(body) <= 262_144 ->
        now = DateTime.utc_now()

        status =
          case verify(config, conn.req_headers, body, now) do
            {:ok, id, deadline, token} -> receive_once(config, id, token, body, deadline, now)
            :invalid -> 400
          end

        send_resp(conn, status, "")

      _ ->
        send_resp(conn, 413, "")
    end
  end

  def call(conn, _), do: send_resp(conn, 404, "")

  def verify(
        %{tenant: tenant, endpoint_id: endpoint, credentials: credentials},
        headers,
        raw,
        now
      ) do
    keys = credentials.()

    with [id] <- header(headers, "webhook-id"),
         true <- Regex.match?(@request_id, id),
         [time] when byte_size(time) in 1..12 <- header(headers, "webhook-timestamp"),
         {seconds, ""} <- Integer.parse(time),
         true <- abs(DateTime.to_unix(now) - seconds) <= 300,
         [signature] <- header(headers, "webhook-signature"),
         true <- signed?(keys, [endpoint, ".", id, ".", time, ".", raw], signature),
         {:ok,
          %{
            "request_id" => ^id,
            "response_token" => token,
            "tenant" => ^tenant,
            "expires_at" => expiry
          }}
         when is_binary(expiry) and is_binary(token) <- JSON.decode(raw),
         true <- Regex.match?(~r/\Avxdr_[A-Za-z0-9_-]{43}\z/, token),
         {:ok, deadline, _} <- DateTime.from_iso8601(expiry),
         :gt <- DateTime.compare(deadline, now) do
      {:ok, id, deadline, token}
    else
      _ -> :invalid
    end
  end

  defp header(headers, name), do: for({^name, value} <- headers, do: value)

  defp signed?(keys, message, signature) do
    digest = :crypto.hash(:sha256, message)

    signatures =
      for "v2a," <> encoded <- String.split(signature, " ", trim: true),
          {:ok, <<value::binary-size(64)>>} <- [Base.decode64(encoded)],
          do: value

    Enum.any?(keys, fn key ->
      Enum.any?(signatures, &:crypto.verify(:eddsa, :none, digest, &1, [key, :ed25519]))
    end)
  end

  defp receive_once(config, id, token, raw, deadline, now) do
    digest = :crypto.hash(:sha256, raw)

    decision =
      Agent.get_and_update(config.seen, fn previous ->
        seen =
          Map.reject(previous, fn {_, {_, _, ends}} -> DateTime.compare(ends, now) != :gt end)

        case admit(Map.get(seen, id), digest) do
          :send when not is_map_key(seen, id) and map_size(seen) >= 1024 ->
            {:busy, seen}

          :send ->
            {:send, Map.put(seen, id, {digest, :sending, deadline})}

          other ->
            {other, seen}
        end
      end)

    case decision do
      :replay ->
        204

      :busy ->
        503

      :conflict ->
        409

      :send ->
        status = respond(config, id, token)
        phase = if status == 204, do: :done, else: :retry
        Agent.update(config.seen, &finish(&1, id, digest, deadline, phase))
        status
    end
  end

  defp finish(seen, id, digest, deadline, phase) do
    case Map.get(seen, id) do
      {^digest, :sending, ^deadline} -> Map.put(seen, id, {digest, phase, deadline})
      _ -> seen
    end
  end

  def admit(nil, _), do: :send
  def admit({digest, :retry, _}, digest), do: :send
  def admit({digest, :sending, _}, digest), do: :busy
  def admit({digest, :done, _}, digest), do: :replay
  def admit(_, _), do: :conflict

  defp respond(config, id, token) do
    case Req.post(config.origin <> "/api/data-requests/" <> id,
           headers: [{"authorization", "Bearer " <> token}],
           json: @response,
           retry: false,
           redirect: false,
           receive_timeout: 3_000,
           connect_options: [timeout: 1_000]
         ) do
      {:ok, %{status: status}} when status in [200, 202] -> 204
      {:ok, %{status: status}} when status in [409, 410, 422] -> status
      _ -> 503
    end
  rescue
    _ -> 503
  end
end
