import { useId, useState } from "react";
import { Button } from "./Button";
import { validateTenantName } from "./navigation/tenantEditValidation";
import { SetupDialog } from "./SetupDialog";

export type TenantCreationStatus = "idle" | "submitting" | "error";

export function CreateTenantModal({
  status,
  onClose,
  onSubmit,
  initialName = "",
}: {
  status: TenantCreationStatus;
  onClose: () => void;
  onSubmit: (name: string) => void;
  initialName?: string;
}) {
  const [name, setName] = useState(initialName);
  const descriptionId = useId();
  const [touched, setTouched] = useState(false);
  const nameError = validateTenantName(name);
  const showError = touched && Boolean(nameError);
  const errorId = useId();
  const busy = status === "submitting";
  return (
    <SetupDialog busy={busy} onClose={onClose} title="New tenant">
      <p className="setup-create-description" id={descriptionId}>
        Give your tenant a name.
      </p>
      <form
        className="setup-create-form"
        onSubmit={(event) => {
          event.preventDefault();
          if (!nameError && !busy) onSubmit(name.trim());
        }}
      >
        <label>
          Tenant name
          <input
            aria-describedby={showError ? errorId : descriptionId}
            aria-invalid={showError || undefined}
            autoComplete="off"
            disabled={busy}
            onChange={(event) => { setName(event.target.value); setTouched(true); }}
            placeholder="e.g. Customer Care"
            required
            value={name}
          />
        </label>
        {showError && <p id={errorId} className="setup-error" role="alert">{nameError}</p>}
        {status === "error" ? (
          <p className="setup-error" role="alert">
            Could not create the tenant. Please try again.
          </p>
        ) : null}
        <div className="setup-create-actions">
          <Button
            disabled={busy}
            onClick={onClose}
            type="button"
            variant="ghost"
          >
            Cancel
          </Button>
          <Button
            className="setup-primary"
            disabled={busy || Boolean(nameError)}
            type="submit"
          >
            {busy ? "Creating…" : "Create tenant"}
          </Button>
        </div>
      </form>
    </SetupDialog>
  );
}
