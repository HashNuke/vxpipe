defmodule Vxpipe.Persistence.Schema.AudioQuality do
  use Ecto.Schema

  @derive {Inspect, only: [:id, :sequence, :final, :partial]}
  schema "call_audio_quality" do
    field(:call_id, :integer)
    field(:stream_key, :string)
    field(:sequence, :integer)
    field(:final, :boolean)
    field(:partial, :boolean)
    field(:snapshot, :map)
    field(:observed_at, :utc_datetime_usec)
  end
end
