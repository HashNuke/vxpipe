defmodule Vxpipe.CallEngine.RoomFormatFixture do
  import ExUnit.Callbacks, only: [on_exit: 1]

  def configure_48k_room do
    app = Vxpipe.CallEngine.Application
    original = Application.fetch_env!(:vxpipe_call_engine, app)
    on_exit(fn -> Application.put_env(:vxpipe_call_engine, app, original) end)

    Application.put_env(
      :vxpipe_call_engine,
      app,
      Keyword.update!(
        original,
        :room_mixer,
        &Keyword.merge(&1, sample_rate: 48_000, frame_samples: 960)
      )
    )
  end
end
