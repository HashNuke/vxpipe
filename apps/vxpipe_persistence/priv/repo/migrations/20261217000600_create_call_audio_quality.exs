defmodule Vxpipe.Persistence.Repo.Migrations.CreateCallAudioQuality do
  use Ecto.Migration

  def change do
    create table(:call_audio_quality) do
      add(:call_id, references(:calls, on_delete: :delete_all), null: false)
      add(:stream_key, :text, null: false)
      add(:sequence, :bigint, null: false)
      add(:final, :boolean, null: false)
      add(:partial, :boolean, null: false)
      add(:snapshot, :map, null: false)
      add(:observed_at, :utc_datetime_usec, null: false)
    end

    create(unique_index(:call_audio_quality, [:call_id, :stream_key]))
    create(index(:call_audio_quality, [:call_id, :observed_at, :id]))

    create(
      constraint(:call_audio_quality, :audio_quality_positive_sequence, check: "sequence > 0")
    )
  end
end
