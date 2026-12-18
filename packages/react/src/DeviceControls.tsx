import { useState } from "react";
import type { LiveCallControls } from "@vxpipe/core";
import type { ConsoleSnapshot } from "./types.js";
import { DeviceMenu } from "./DeviceMenu.js";
import { Icon } from "./Icon.js";

export function DeviceControls({
  snapshot,
  controls,
  theme = "dark",
}: {
  snapshot: ConsoleSnapshot;
  controls: LiveCallControls;
  theme?: "light" | "dark";
}) {
  const [error, setError] = useState("");
  const active = snapshot.state === "connected";
  const act = async (operation: () => Promise<void>) => {
    setError("");
    try {
      await operation();
    } catch {
      setError("Device change failed. Check device permissions and try again.");
    }
  };
  return (
    <DeviceControlsView
      microphone={snapshot.microphone}
      speakerMuted={snapshot.speakerMuted}
      devices={snapshot.devices}
      inputDevice={snapshot.inputDevice}
      outputDevice={snapshot.outputDevice}
      error={error}
      theme={theme}
      onToggleMicrophone={active && snapshot.microphone !== "denied"
        ? () => act(() => controls.setMicrophone(snapshot.microphone !== "on"))
        : undefined}
      onToggleSpeaker={() => act(() => controls.setSpeakerMuted(!snapshot.speakerMuted))}
      onSelectInput={(value) => act(() => controls.selectDevice("input", value))}
      onSelectOutput={(value) => act(() => controls.selectDevice("output", value))}
    />
  );
}

type DeviceControlsViewProps = Pick<ConsoleSnapshot,
  "microphone" | "speakerMuted" | "devices" | "inputDevice" | "outputDevice"
> & {
  theme: "light" | "dark";
  error?: string;
  onToggleMicrophone?: () => void;
  onToggleSpeaker: () => void;
  onSelectInput: (value: string) => void;
  onSelectOutput: (value: string) => void;
};

export function DeviceControlsView({
  microphone, speakerMuted, devices, inputDevice, outputDevice, theme, error,
  onToggleMicrophone, onToggleSpeaker, onSelectInput, onSelectOutput,
}: DeviceControlsViewProps) {
  return (
    <div className="vx-devices">
      <div className="vx-device-row">
        <div className="vx-device-group" role="group" aria-label="Input audio">
          <button
            className="vx-button vx-icon-button"
            aria-label={
              microphone === "on"
                ? "Mute microphone"
                : "Enable microphone"
            }
            aria-pressed={microphone === "on"}
            title={
              microphone === "on"
                ? "Mute microphone"
                : "Enable microphone"
            }
            disabled={!onToggleMicrophone}
            onClick={onToggleMicrophone}
          >
            <Icon name="mic" />
            {microphone !== "on" && (
              <span className="vx-mute-slash" aria-hidden="true" />
            )}
          </button>
          <DeviceMenu
            devices={devices.inputs}
            disabled={!onToggleMicrophone}
            label="Input device"
            onSelect={onSelectInput}
            theme={theme}
            value={inputDevice}
          />
        </div>
        <div className="vx-device-group" role="group" aria-label="Output audio">
          <button
            className="vx-button vx-icon-button"
            aria-label={
              speakerMuted ? "Unmute speaker" : "Mute speaker"
            }
            aria-pressed={speakerMuted}
            title={speakerMuted ? "Unmute speaker" : "Mute speaker"}
            onClick={onToggleSpeaker}
          >
            <Icon name="speaker" />
            {speakerMuted && (
              <span className="vx-mute-slash" aria-hidden="true" />
            )}
          </button>
          <DeviceMenu
            devices={devices.outputs}
            disabled={!devices.outputSelection}
            label="Output device"
            onSelect={onSelectOutput}
            theme={theme}
            value={outputDevice}
          />
        </div>
      </div>
      {microphone === "denied" && (
        <p>Microphone access is blocked. You can still type.</p>
      )}
      {!devices.outputSelection && (
        <p>This browser uses your system output device.</p>
      )}
      {error && (
        <p className="vx-error" role="alert">
          {error}
        </p>
      )}
    </div>
  );
}
