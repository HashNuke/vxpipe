defmodule Vxpipe.Persistence.Repo.Migrations.BindDataRequestTokens do
  use Ecto.Migration

  def change do
    # Historical requests have no token and cannot authenticate.
    alter table(:data_requests) do
      add(:token_digest, :binary)
    end
  end
end
