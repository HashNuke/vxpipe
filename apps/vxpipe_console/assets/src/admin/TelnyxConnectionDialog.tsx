import { Building2 } from "lucide-react";
import { useEffect, useId, useRef, useState, type ReactNode } from "react";
import { Button } from "./Button";
import { CredentialTestButton } from "./CredentialTestButton";
import { UnsupportedCredentialTestButton } from "./UnsupportedCredentialTestButton";
import { credentialInputClass } from "./credentials/ApiKeyCredentialFields";
import { ConnectionHeader, ConnectionMessage, CredentialSummary } from "./ConnectionDetails";
import { TelnyxCredentialFields } from "./credentials/TelnyxCredentialFields";
import { SetupDialog } from "./SetupDialog";
import { TelnyxWebhookField } from "./TelnyxWebhookField";
import { telnyxWebhookUrl } from "./setupPublicOrigin";
import { validateCredentialDraft } from "./validateCredentialDraft";
import type { CredentialDraft, CredentialField, CredentialTest, CredentialTestResult } from "./serviceTypes";
import type { ServiceModalState } from "./ServiceSetupModal";
import type { SetupConnection, SetupServiceScope } from "./setupCatalog";

export type TelnyxConnectionChanges = {
  application_id?: string | null;
  credentials?: { api_key?: string; public_key?: string } | null;
};
export type TelnyxConnectionDialogProps = {
  content?: ReactNode;
  wrapForm?: (form: ReactNode) => ReactNode;
  formKey?: string;
  state: ServiceModalState;
  scope: SetupServiceScope;
  connections?: SetupConnection[];
  platformConnections?: SetupConnection[];
  applicationId?: string;
  platformApplicationId?: string;
  applicationExists?: boolean;
  canEditCredentials?: boolean;
  canEditApplication?: boolean;
  publicOrigin?: string;
  webhookUrls?: { platform: string; tenant: string | null };
  onClose: () => void;
  onSave: (changes: TelnyxConnectionChanges) => void;
  onTest?: CredentialTest;
};
import telnyxIcon from "./assets/icons/telnyx.png";
import "./connection.css";

/** Keep the frame mounted while its settings, selection, or form changes. */
export function TelnyxConnectionDialog({ content, formKey, wrapForm, ...props }: TelnyxConnectionDialogProps) {
  const [testing, setTesting] = useState(false);
  const busy = testing || props.state.status === "submitting" || props.state.status === "testing";
  const onTest = props.onTest;
  const testCredentials: CredentialTest | undefined = onTest ? async (draft, context) => {
    setTesting(true);
    try {
      return context ? await onTest(draft, context) : await onTest(draft);
    } finally {
      setTesting(false);
    }
  } : undefined;
  const selected = props.connections?.find(item => item.provider === "telnyx");
  const tenant = props.scope.kind === "tenant";
  const canEditSelected = selected && !(tenant && selected.source === "platform")
    && props.canEditCredentials !== false && (!tenant || props.canEditApplication !== false);

  const form = <TelnyxConnectionForm key={formKey} {...props} onTest={testCredentials} />;
  return <SetupDialog title="Telnyx" anchorTop busy={busy} onClose={props.onClose}
    initialFocusSelector={wrapForm ? '[data-telnyx-settings]' : canEditSelected && !content ? "[data-connection-edit]"
      : content || selected ? "[aria-label='Close dialog']" : undefined}
    headerContent={<ConnectionHeader name="Telnyx" scope={props.scope}
      logo={<img src={telnyxIcon} alt="" width={28} height={28} />} />}>
    {content ?? (wrapForm ? wrapForm(form) : form)}
  </SetupDialog>;
}

function TelnyxConnectionForm({
  state, scope, connections = [], platformConnections = [], applicationId = "",
  platformApplicationId = "", applicationExists = true, publicOrigin, webhookUrls,
  canEditCredentials = true, canEditApplication = true,
  onClose, onSave, onTest,
}: TelnyxConnectionDialogProps) {
  const tenant = scope.kind === "tenant";
  const selected = connections.find(item => item.provider === "telnyx");
  const platform = platformConnections.find(item => item.provider === "telnyx");
  const initiallyInherited = tenant && selected?.source === "platform";
  const canReplaceCredentials = canEditCredentials && (!tenant || canEditApplication);
  const [inheritedCredentials, setInheritedCredentials] = useState(initiallyInherited);
  const [editingCredentials, setEditingCredentials] = useState(!selected && !initiallyInherited && canReplaceCredentials);
  const initiallyInheritedApplication = tenant && !applicationId && initiallyInherited;
  const [inheritedApplication, setInheritedApplication] = useState(initiallyInheritedApplication);
  const [application, setApplication] = useState(applicationId || (!tenant || initiallyInherited ? platformApplicationId : ""));
  const [apiKey, setApiKey] = useState("");
  const [publicKey, setPublicKey] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [applicationError, setApplicationError] = useState(false);
  const [testResult, setTestResult] = useState<CredentialTestResult | { status: "testing" } | null>(null);
  const [serverMessage, setServerMessage] = useState(state.message);
  useEffect(() => {
    if (state.message) {
      setServerMessage(state.message);
      setError(null);
      setTestResult(null);
    }
  }, [state.message]);
  const testing = state.status === "testing" || testResult?.status === "testing";
  const pending = state.status === "submitting" || testing;
  const credentialsChanged = canReplaceCredentials && editingCredentials && !inheritedCredentials;
  const effectiveScope = inheritedCredentials && inheritedApplication ? { kind: "platform" as const } : scope;
  const webhookUrl = webhookUrls
    ? effectiveScope.kind === "platform" ? webhookUrls.platform : webhookUrls.tenant
    : publicOrigin ? telnyxWebhookUrl(publicOrigin, effectiveScope) : null;
  const effectiveConnection = inheritedCredentials ? initiallyInherited ? selected : platform
    : initiallyInherited ? undefined : selected;

  const savedOwn = selected && !initiallyInherited && !inheritedCredentials;
  const credentialId = savedOwn ? selected.credentialId : undefined;
  const savedFields: CredentialField[] = effectiveConnection?.savedFields ?? (
    effectiveConnection?.status === "connected"
      ? effectiveConnection.telephonyPublicKeyConfigured ? ["apiKey", "publicKey"] : ["apiKey"]
      : []
  );

  function clearFeedback() {
    setError(null);
    setTestResult(null);
    setServerMessage(undefined);
  }

  function editCredentials() {
    setInheritedCredentials(false);
    setEditingCredentials(true);
    clearFeedback();
    if (tenant && inheritedCredentials) {
      setInheritedApplication(false);
      setApplication("");
      setApplicationError(false);
    }
  }

  function keepSaved() {
    setApiKey("");
    setPublicKey("");
    setEditingCredentials(false);
    clearFeedback();
  }

  function usePlatformCredentials() {
    setInheritedCredentials(true);
    setEditingCredentials(false);
    setApiKey("");
    setPublicKey("");
    clearFeedback();
  }
  const credentialChanges: NonNullable<TelnyxConnectionChanges["credentials"]> = {
    ...(apiKey ? { api_key: apiKey } : {}),
    ...(publicKey.trim() ? { public_key: publicKey.trim() } : {}),
  };
  const updatingCredentials = credentialsChanged && (!savedOwn || Object.keys(credentialChanges).length > 0);

  function save(focusApplication: () => void) {
    clearFeedback();
    const resolvedApplication = inheritedApplication ? platformApplicationId : application.trim();
    const nextApplication = inheritedApplication ? null : resolvedApplication || null;
    const initialApplication = tenant ? applicationId || null : platformApplicationId || null;
    const updateApplication = canEditApplication &&
      (nextApplication !== initialApplication || inheritedApplication !== initiallyInheritedApplication ||
        (tenant && updatingCredentials) ||
        (!applicationExists && !selected));
    const changes: TelnyxConnectionChanges = {};

    if (updateApplication || updatingCredentials) {
      if (!/^[\x21-\x7e]{1,128}$/.test(resolvedApplication) ||
          (tenant && !inheritedApplication && resolvedApplication === platformApplicationId)) {
        setError("Enter a separate Voice API application ID without spaces.");
        setApplicationError(true);
        focusApplication();
        return;
      }
    }
    if (updateApplication) changes.application_id = nextApplication;
    if (updatingCredentials) {
      const invalid = validateCredentialDraft({ provider: "telnyx", values: {
        apiKey: apiKey || (savedOwn && savedFields.includes("apiKey") ? "saved" : ""),
        ...(credentialChanges.public_key ? { publicKey: credentialChanges.public_key } : {}),
      } });
      if (invalid || (!credentialChanges.public_key && !(savedOwn && savedFields.includes("publicKey")))) {
        setApplicationError(false);
        setError(invalid ?? "Enter the public key.");
        return;
      }
      changes.credentials = credentialChanges;
    } else if (canEditCredentials && inheritedCredentials && !initiallyInherited && selected) {
      changes.credentials = null;
    }
    if (Object.keys(changes).length) onSave(changes);
    else onClose();
  }

  async function testCredentials() {
    if (!onTest) return;
    clearFeedback();
    const draft: CredentialDraft = { provider: "telnyx", values: {
      ...(apiKey ? { apiKey } : {}),
      ...(credentialChanges.public_key ? { publicKey: credentialChanges.public_key } : {}),
    } };
    if (!credentialId || Object.keys(draft.values).length > 0) {
      const invalid = validateCredentialDraft({
        ...draft, values: { ...draft.values, apiKey: apiKey || (credentialId ? "saved" : "") },
      });
      if (invalid) {
        setError(invalid);
        return;
      }
    }

    setTestResult({ status: "testing" });
    try {
      setTestResult(credentialId ? await onTest(draft, { credentialId }) : await onTest(draft));
    } catch {
      setTestResult({ status: "error", message: "Credentials could not be tested. Try again." });
    }
  }

  const feedbackError = error ?? serverMessage ?? (testResult?.status === "error" ? testResult.message : null);
  const feedback = feedbackError ? { kind: "error" as const, text: feedbackError }
    : testResult?.status === "valid" ? { kind: "success" as const, text: "Credentials tested successfully." }
      : null;

  return <TelnyxConnectionView
    credentials={{
      selected, inherited: inheritedCredentials, savedFields, hints: effectiveConnection?.secretHints,
      usePlatform: canEditCredentials && tenant && !inheritedCredentials && platform ? usePlatformCredentials : undefined,
      override: canReplaceCredentials && inheritedCredentials ? editCredentials : undefined,
      edit: canReplaceCredentials && savedOwn ? editingCredentials ? keepSaved : editCredentials : undefined,
      draft: credentialsChanged ? {
        apiKey, publicKey, savedOwn: !!savedOwn,
        changeKey: value => { setApiKey(value); clearFeedback(); },
        changePublicKey: value => { setPublicKey(value); clearFeedback(); },
      } : undefined,
    }}
    application={{
      platform: inheritedApplication || !tenant, value: inheritedApplication ? platformApplicationId : application,
      invalid: applicationError, webhookUrl,
      change: canEditApplication && !inheritedApplication
        ? value => { setApplication(value); setApplicationError(false); clearFeedback(); } : undefined,
      override: canEditApplication && inheritedApplication
        ? () => { setInheritedApplication(false); clearFeedback(); } : undefined,
      usePlatform: canEditApplication && tenant && !inheritedApplication && inheritedCredentials && platformApplicationId
        ? () => { setInheritedApplication(true); setApplicationError(false); clearFeedback(); } : undefined,
    }}
    pending={pending} testing={testing} saving={state.status === "submitting"} feedback={feedback}
    test={canEditCredentials && (credentialId || credentialsChanged) && onTest
      ? testResult?.status === "unsupported" ? "unsupported" : testCredentials : undefined}
    onSave={save} onClose={onClose}
  />;
}

export function TelnyxConnectionView({
  credentials, application, pending, testing, saving, feedback, test, onClose, onSave,
}: {
  credentials: {
    selected?: SetupConnection;
    inherited: boolean;
    savedFields: CredentialField[];
    hints?: SetupConnection["secretHints"];
    usePlatform?: () => void;
    override?: () => void;
    edit?: () => void;
    draft?: {
      apiKey: string; publicKey: string; savedOwn: boolean;
      changeKey: (value: string) => void; changePublicKey: (value: string) => void;
    };
  };
  application: {
    platform: boolean; value: string; invalid: boolean; webhookUrl?: string | null;
    change?: (value: string) => void; override?: () => void; usePlatform?: () => void;
  };
  pending: boolean;
  testing: boolean;
  saving: boolean;
  feedback?: { text: string; kind: "error" | "success" } | null;
  test?: "unsupported" | (() => void);
  onClose: () => void;
  onSave: (focusApplication: () => void) => void;
}) {
  const id = useId();
  const { selected, inherited: inheritedCredentials, savedFields, draft } = credentials;
  const credentialsChanged = !!draft;
  const { webhookUrl } = application;
  const fieldsRef = useRef<HTMLDivElement>(null);
  const editRef = useRef<HTMLButtonElement>(null);
  const bodyRef = useRef<HTMLDivElement>(null);
  const applicationRef = useRef<HTMLInputElement>(null);
  useEffect(() => {
    if (bodyRef.current?.closest("[inert]")) return;
    if (credentialsChanged) fieldsRef.current?.querySelector("input")?.focus();
    else if (!inheritedCredentials && editRef.current) editRef.current.focus();
    else if (selected) bodyRef.current?.closest("[role=dialog]")
      ?.querySelector<HTMLButtonElement>("[aria-label='Close dialog']")?.focus();
    else applicationRef.current?.focus();
  }, [credentialsChanged, inheritedCredentials, selected]);

  return (
    <form className="connection-form" noValidate onSubmit={event => { event.preventDefault(); onSave(() => applicationRef.current?.focus()); }}>
      <div className="connection-body" ref={bodyRef}>
        <section aria-labelledby={`${id}-credentials`}>
          <div className="connection-heading">
            <h3 id={`${id}-credentials`}>Credentials</h3>
            <div className="connection-actions">
              {credentials.usePlatform ? <Button type="button" variant="ghost" aria-label="Use platform default for credentials" disabled={pending} onClick={credentials.usePlatform}>Use platform default</Button> : null}
              {credentials.override ? <Button type="button" variant="ghost" aria-label="Override credentials" disabled={pending} onClick={credentials.override}>Override</Button>
                : credentials.edit ? <Button ref={editRef} data-connection-edit type="button" variant="ghost" aria-label={draft ? undefined : "Edit credentials"} disabled={pending}
                  onClick={credentials.edit}>{draft ? "Keep saved" : "Edit"}</Button> : null}
            </div>
          </div>
          {credentialsChanged ? <div className="connection-fields" ref={fieldsRef}>
            <TelnyxCredentialFields value={draft.apiKey} disabled={pending} onChange={draft.changeKey}
              placeholder={draft.savedOwn && savedFields.includes("apiKey") ? "Leave blank to keep saved API key" : "Enter API key"}
              showPublicKey publicKey={draft.publicKey}
              publicKeyPlaceholder={draft.savedOwn && savedFields.includes("publicKey") ? "Leave blank to keep saved Public key" : "Enter public key"}
              onPublicKeyChange={draft.changePublicKey} />
          </div> : inheritedCredentials && !savedFields.length
            ? <p className="connection-hint">This tenant uses the platform credentials.</p>
            : <CredentialSummary fields={["apiKey", "publicKey"]} saved={savedFields} hints={credentials.hints} />}
        </section>

        <section aria-labelledby={`${id}-voice`}>
          <div className="connection-heading">
            <div><h3 id={`${id}-voice`}>Voice application</h3><p className="connection-source">
              {application.platform ? <Building2 size={13} aria-hidden="true" /> : null}
              {application.platform ? "Platform default" : "Tenant override"}
            </p></div>
            {application.override ? <Button type="button" aria-label="Override voice application" disabled={pending} onClick={() => { application.override?.(); applicationRef.current?.focus(); }}>Override</Button>
              : application.usePlatform ? <Button type="button" aria-label="Use platform default for voice application" disabled={pending}
                onClick={application.usePlatform}>Use platform default</Button> : null}
          </div>
          <label className="connection-field" htmlFor={`${id}-application`}>Voice API application ID
          <input id={`${id}-application`} ref={applicationRef} className={`${credentialInputClass} connection-application-value`}
            value={application.value} readOnly={!application.change} disabled={pending}
            maxLength={128} spellCheck={false} placeholder="Enter application ID" aria-invalid={application.invalid}
            aria-describedby={`${id}-application-hint`}
            onChange={event => application.change?.(event.target.value)} /></label>
          <p id={`${id}-application-hint`} className="connection-hint">
            {application.platform ? "Shared across tenants. Each phone number routes to its assigned flow." : "Use a separate voice application for this tenant."}
          </p>
          {webhookUrl ? <div className="connection-webhook"><TelnyxWebhookField key={webhookUrl} url={webhookUrl} /></div> : null}
        </section>
      </div>
      <ConnectionMessage message={feedback} />
      <footer className="connection-footer">
        {test ? test === "unsupported"
          ? <UnsupportedCredentialTestButton />
          : <CredentialTestButton className="mr-auto" testing={testing} disabled={pending} onClick={test} />
          : null}
        <span className="sr-only" aria-live="polite">{testing ? "Testing credentials…" : ""}</span>
        <Button type="button"  variant="ghost" disabled={pending} onClick={onClose}>Cancel</Button>
        <Button variant="primary" type="submit" disabled={pending}>{saving ? "Saving…" : "Save"}</Button>
      </footer>
    </form>
  );
}
