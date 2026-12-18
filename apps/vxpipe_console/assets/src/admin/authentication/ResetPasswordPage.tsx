import { AccessBackLink } from "./AccessBackLink";
import { useState, type FormEvent } from "react";
import { Button } from "../Button";
import { PageHeader } from "../PageHeader";
import { validatePassword } from "./access";
import { FormMessage } from "./FormField";
import { PasswordFields } from "./PasswordFields";
import type { SaveResult } from "./types";
export function ResetPasswordPage({
  canReset,
  email,
  onReset,
  backHref,
  onBack,
}: {
  canReset: boolean;
  email: string;
  onReset: (password: string) => Promise<SaveResult>;
  backHref: string;
  onBack: () => void;
}) {
  const [password, setPassword] = useState("");
  const [confirmation, setConfirmation] = useState("");
  const [error, setError] = useState<string>();
  const [saved, setSaved] = useState(false);
  const [pending, setPending] = useState(false);
  if (!canReset)
    return (
      <main className="access-page">
        <PageHeader
          title="Access unavailable"
          description="Your role cannot reset this account's password."
        />
      </main>
    );
  async function submit(event: FormEvent) {
    event.preventDefault();
    setSaved(false);
    const problem = validatePassword(password, confirmation);
    if (problem) {
      setError(problem);
      return;
    }
    setPending(true);
    try {
      const result = await onReset(password);
      setError(result.error);
      setSaved(!result.error);
    } catch {
      setError("Password could not be saved. Try again.");
    } finally {
      setPending(false);
      setPassword("");
      setConfirmation("");
    }
  }
  return (
    <main className="access-page access-narrow">
      <AccessBackLink path={backHref} onNavigate={onBack}>
        Back to user
      </AccessBackLink>
      <PageHeader
        title="Reset password"
        description={`Set a new password for ${email}.`}
      />
      <p className="access-muted">
        Their current sessions will be signed out. No email will be sent.
      </p>
      <form className="access-form" onSubmit={submit}>
        <PasswordFields
          password={password}
          confirmation={confirmation}
          onPassword={setPassword}
          onConfirmation={setConfirmation}
          label="New password"
          disabled={pending}
        />
        {error ? <FormMessage error>{error}</FormMessage> : null}
        {saved ? (
          <FormMessage>
            Password updated. The user can sign in with the new password.
          </FormMessage>
        ) : null}
        <div className="access-actions">
          <Button className="access-primary" type="submit" disabled={pending}>
            {pending ? "Saving…" : "Set password"}
          </Button>
          <Button
            type="button"
            variant="ghost"
            onClick={onBack}
          >
            Cancel
          </Button>
        </div>
      </form>
    </main>
  );
}
