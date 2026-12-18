import { useId, useState, type KeyboardEvent } from "react";
import type { LiveCallControls } from "@vxpipe/core";
import { Icon } from "./Icon.js";

export function Composer({
  controls,
  disabled,
}: {
  controls: LiveCallControls;
  disabled: boolean;
}) {
  const [draft, setDraft] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError] = useState("");
  const send = async (text: string) => {
    setPending(true);
    setError("");
    try {
      await controls.sendText(text);
      setDraft("");
    } catch {
      setError(
        "Message wasn't sent. Your draft is here; try again when connected.",
      );
    } finally {
      setPending(false);
    }
  };
  return (
    <ComposerView
      draft={draft}
      disabled={disabled}
      pending={pending}
      error={error}
      onChange={setDraft}
      onSend={send}
    />
  );
}

export function ComposerView({
  draft,
  disabled,
  pending,
  error,
  onChange,
  onSend,
}: {
  draft: string;
  disabled: boolean;
  pending: boolean;
  error?: string;
  onChange: (draft: string) => void;
  onSend: (text: string) => void;
}) {
  const id = useId();
  const send = () => {
    if (!pending && !disabled && draft.trim()) onSend(draft.trim());
  };
  const onKeyDown = (event: KeyboardEvent<HTMLTextAreaElement>) => {
    if (
      event.key === "Enter" &&
      !event.shiftKey &&
      !event.nativeEvent.isComposing
    ) {
      event.preventDefault();
      send();
    }
  };
  return (
    <div className="vx-composer">
      <form
        onSubmit={(event) => {
          event.preventDefault();
          send();
        }}
      >
        <label className="vx-sr-only" htmlFor={id}>
          Message
        </label>
        <div className="vx-composer-input-row">
          <textarea
            id={id}
            value={draft}
            onChange={(event) => onChange(event.target.value)}
            onKeyDown={onKeyDown}
            placeholder={
              disabled
                ? "Start a call to send a message"
                : "Type a message, or speak…"
            }
            disabled={disabled || pending}
            rows={2}
          />
          <button
            className="vx-button vx-primary"
            type="submit"
            aria-label="Send message"
            disabled={disabled || pending || !draft.trim()}
          >
            <Icon name="send" />
            {pending ? "Sending" : "Send"}
          </button>
        </div>
      </form>
      {error && (
        <p className="vx-error" role="alert">
          {error}
        </p>
      )}
    </div>
  );
}
