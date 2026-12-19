import { type ReactNode, useEffect, useRef, useState } from "react";
import { Pause, Play } from "lucide-react";
import { timestamp } from "./recordingTimestamp";

export type Playback = { duration: number; seek: (seconds: number) => void };

export function RecordingPlayer({ src, children, onPlayback }: {
  src: string;
  children: ReactNode;
  onPlayback?: (playback: Playback | null) => void;
}) {
  const media = useRef<HTMLAudioElement>(null);
  const [playing, setPlaying] = useState(false);
  const [duration, setDuration] = useState(0);
  const [position, setPosition] = useState(0);
  const [failed, setFailed] = useState(false);

  function seek(seconds: number) {
    if (media.current) media.current.currentTime = seconds;
    setPosition(seconds);
  }

  useEffect(() => {
    if (failed || !duration || !onPlayback) return;
    onPlayback({ duration, seek });
    return () => onPlayback(null);
  }, [duration, failed, onPlayback]);

  async function toggle() {
    const audio = media.current;
    if (!audio) return;
    if (!audio.paused) return audio.pause();
    try {
      await audio.play();
    } catch (error) {
      if (!(error instanceof DOMException && error.name === "AbortError")) setFailed(true);
    }
  }

  if (failed) return <>
    <span role="status">Playback unavailable</span>
    {children}
  </>;

  const Icon = playing ? Pause : Play;
  const action = playing ? "Pause recording" : "Play recording";
  return (
    <div className="flex min-w-0 flex-1 items-center gap-2 tabular-nums">
      <audio
        aria-label="Call recording"
        ref={media}
        src={src}
        preload="metadata"
        onLoadedMetadata={({ currentTarget }) => {
          if (Number.isFinite(currentTarget.duration)) setDuration(currentTarget.duration);
        }}
        onTimeUpdate={({ currentTarget }) => setPosition(currentTarget.currentTime)}
        onPlay={() => setPlaying(true)}
        onPause={() => setPlaying(false)}
        onError={() => setFailed(true)}
      />
      <button
        type="button"
        aria-label={action}
        title={action}
        className="grid size-8 shrink-0 place-items-center rounded-full bg-[var(--admin-ink)] hover:opacity-80 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-[var(--admin-ink)]"
        onClick={toggle}
      >
        <Icon aria-hidden="true" className="size-3.5 text-[var(--admin-panel)]" fill="currentColor" />
      </button>
      <span>{timestamp(position)}</span>
      <input
        aria-label="Seek recording"
        aria-valuetext={`${timestamp(position)} of ${timestamp(duration)}`}
        className="h-8 w-0 min-w-0 flex-1 cursor-pointer accent-[var(--admin-ink)] disabled:cursor-default"
        type="range"
        min={0}
        max={duration}
        step={0.1}
        disabled={!duration}
        value={position}
        onChange={({ currentTarget }) => seek(currentTarget.valueAsNumber)}
      />
      <span>{duration ? timestamp(duration) : "–:––"}</span>
      <div role="group" aria-label="Recording actions" className="flex shrink-0 items-center rounded-md border border-[var(--control-border)] bg-[var(--admin-panel)]">
        {children}
        <select
          aria-label="Playback speed"
          title="Playback speed"
          className="recording-speed h-8 cursor-pointer rounded-r-md border-l border-[var(--control-border)] bg-[var(--admin-panel)] pl-2 hover:bg-[var(--admin-soft)]"
          defaultValue="1"
          onChange={({ currentTarget }) => {
            if (media.current) media.current.playbackRate = Number(currentTarget.value);
          }}
        >
          {[0.75, 1, 1.25, 1.5, 2].map(rate => <option key={rate} value={rate}>{rate}×</option>)}
        </select>
      </div>
    </div>
  );
}
