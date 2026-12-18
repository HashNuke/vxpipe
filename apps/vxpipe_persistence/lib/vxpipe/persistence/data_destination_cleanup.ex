defmodule Vxpipe.Persistence.DataDestinationCleanup do
  @moduledoc "Disables marked webhook registrations after their grace period."
  use Oban.Worker,
    queue: :maintenance,
    max_attempts: 3,
    unique: [period: :infinity, states: :incomplete]

  import Ecto.Query
  alias Vxpipe.Persistence.{DataDestinationRetirement, Repo}
  alias Vxpipe.Persistence.Schema.DataDestination

  @private [log: false, telemetry_event: nil]

  @impl Oban.Worker
  def perform(_job), do: sweep(Repo, DateTime.utc_now())

  def sweep(repo, now) do
    cutoff = DataDestinationRetirement.cutoff(now)
    expired = from(d in DataDestination, where: is_nil(d.disabled_at) and d.retired_at <= ^cutoff)

    repo.update_all(expired, [set: [disabled_at: now, ciphertext: nil, key_id: nil]], @private)
    :ok
  end
end
