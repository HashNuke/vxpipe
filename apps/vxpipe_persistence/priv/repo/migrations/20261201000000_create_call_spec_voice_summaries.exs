defmodule Vxpipe.Persistence.Repo.Migrations.CreateCallSpecVoiceSummaries do
  use Ecto.Migration

  def change do
    create table(:call_spec_voice_summaries, primary_key: false) do
      add(:call_spec_id, references(:call_specs, on_delete: :delete_all),
        primary_key: true,
        null: false
      )

      add(:field_key, :text, primary_key: true, null: false)
      add(:provider, :text, null: false)
      add(:credential_name, :text, null: false)
      add(:voice_id, :text, null: false)
      add(:summary, :text, null: false)
      add(:updated_at, :timestamptz, null: false)
    end
  end
end
