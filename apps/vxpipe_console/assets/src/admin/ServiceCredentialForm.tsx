import { ConnectionMessage, CredentialSummary, credentialLabels } from "./ConnectionDetails";
import type { SetupConnection, SetupServiceScope } from "./setupCatalog";
import { useEffect, useEffectEvent, useId, useRef, useState, type ReactNode } from "react";


import { Button } from "./Button";
import { CredentialTestButton } from "./CredentialTestButton";
import { UnsupportedCredentialTestButton } from "./UnsupportedCredentialTestButton";
import { credentialRegions } from "./credentials/credentialRegions";
import {
  ApiKeyCredentialFields,
  credentialInputClass,
} from "./credentials/ApiKeyCredentialFields";
import { TelnyxCredentialFields } from "./credentials/TelnyxCredentialFields";
import { TwilioCredentialFields } from "./credentials/TwilioCredentialFields";
import type {
  CredentialDraft,
  CredentialField,
  CredentialSetupStatus,
  CredentialTest,
  CredentialTestResult,
  ServiceProvider,
} from "./serviceTypes";
import { validateCredentialDraft } from "./validateCredentialDraft";
import { setupProviders } from "./setupCatalog";

const providers = setupProviders.map((provider) => ({
  value: provider.id,
  label: provider.name,
}));
const apiKeyProviders: ReadonlySet<ServiceProvider> = new Set([
  "soniox",
  "inworld",
  "sarvam",
  "assemblyai",
  "fish_audio",
  "minimax",
  "cartesia",
  "elevenlabs",
  "morse_code_api",
  "deepgram",
  "google",
  "jev",
  "openai",
  "rime",
  "zenmux",
  "mistral",
  "deepseek",
  "openrouter",
  "fireworks",
]);
const credentialTestUnavailableProviders: ReadonlySet<ServiceProvider> = new Set([
  "fireworks",
  "assemblyai",
  "fish_audio",
  "cartesia",
  "elevenlabs",
]);

export function ServiceCredentialForm({
  initialProvider = "google",
  initialBaseUrl = "",
  providerLocked = false,
  showCancel = true,
  showProvider = true,
  showTelnyxPublicKey = false,
  morseProviderEnabled = false,
  status,
  submitLabel = "Save",
  submittingLabel = "Saving…",
  message,
  onCancel,
  onSubmit,
  onTest,
  beforeActions,
  savedFields = [],
  bindingName,
  scope,
  connection,
  sectionActions,
}: {
  initialProvider?: ServiceProvider;
  initialBaseUrl?: string;
  providerLocked?: boolean;
  showCancel?: boolean;
  showProvider?: boolean;
  showTelnyxPublicKey?: boolean;
  morseProviderEnabled?: boolean;
  status: CredentialSetupStatus;
  submitLabel?: string;
  submittingLabel?: string;
  message?: string;
  onCancel: () => void;
  onSubmit: (draft: CredentialDraft) => void;
  onTest?: CredentialTest;
  beforeActions?: ReactNode;
  bindingName?: string;
  savedFields?: CredentialField[];
  scope?: SetupServiceScope;
  connection?: SetupConnection;
  sectionActions?: ReactNode;
}) {
  const [provider, setProvider] = useState<ServiceProvider>(initialProvider);
  const [editing, setEditing] = useState(false);
  const savedOrigin = connection?.settings?.base_url ?? initialBaseUrl;
  const [baseUrl, setBaseUrl] = useState(savedOrigin);
  const [region, setRegion] = useState(connection?.settings?.region ?? "");
  const [serviceName, setServiceName] = useState(bindingName ?? initialProvider);
  const [apiKey, setApiKey] = useState("");
  const [publicKey, setPublicKey] = useState("");
  const supportedProvider =
    apiKeyProviders.has(provider) || provider === "telnyx" || provider === "twilio";
  const supportsCredentialTest = supportedProvider && !credentialTestUnavailableProviders.has(provider);
  const regionOptions = credentialRegions[provider];
  const morse = provider === "morse_code_api";
  const connectionError = "Morse API could not be reached. Check the Base URL and try again.";
  const includePublicKey = provider === "telnyx" && showTelnyxPublicKey;
  const [accountSid, setAccountSid] = useState(connection?.settings?.account_sid ?? "");
  const [authToken, setAuthToken] = useState("");
  const [validationMessage, setValidationMessage] = useState<string | null>(
    null,
  );
  const [testResult, setTestResult] = useState<
    CredentialTestResult | { status: "testing" } | null
  >(null);

  function clearSecrets() {
    setApiKey("");
    setPublicKey("");
    if (!scope) setAccountSid("");
    setAuthToken("");
  }

  function clearTestResult() {
    setTestResult(null);
    setValidationMessage(null);
    setServerMessage(undefined);
  }

  function draft(): CredentialDraft {
    const name = provider === "fish_audio" ? serviceName.trim()
      : provider === "zenmux" ? bindingName ?? provider : undefined;
    if (morse) return { provider, values: { baseUrl: baseUrl.trim() } };
    return {
      provider,
      ...(name ? { name } : {}),
      values:
        provider === "twilio"
          ? { accountSid, authToken }
          : {
              apiKey,
              ...(regionOptions ? { region } : {}),
              ...(includePublicKey && publicKey.trim()
                ? { publicKey: publicKey.trim() }
                : {}),
            },
    };
  }

  function changes(next: CredentialDraft): CredentialDraft {
    if (!connection) return next;
    if (morse) return { ...next, values: next.values.baseUrl === savedOrigin ? {} : next.values };
    const { apiKey, publicKey, authToken } = next.values;
    return { ...next, values: {
      ...(apiKey ? { apiKey } : {}),
      ...(publicKey ? { publicKey } : {}),
      ...(authToken ? { authToken } : {}),
      ...(region && region !== connection.settings?.region ? { region } : {}),
      ...(provider === "twilio" && accountSid !== (connection.settings?.account_sid ?? "") ? { accountSid } : {}),
    } };
  }

  function locallyValidDraft(forTest = false) {
    setTestResult(null);
    setServerMessage(undefined);
    if (provider === "fish_audio" && !serviceName.trim()) {
      setValidationMessage("Enter a service name.");
      return null;
    }
    if (!supportedProvider) return null;
    const nextDraft = draft();
    const changedDraft = changes(nextDraft);
    const unchanged = Object.keys(changedDraft.values).length === 0;
    if (connection && unchanged && (!forTest || connection.credentialId)) {
      setValidationMessage(null);
      return changedDraft;
    }
    const keepApiKey = !apiKey && savedFields.includes("apiKey") && (connection || (!forTest && regionOptions));
    const keepAuthToken = !authToken && connection && savedFields.includes("authToken");
    const validationDraft = {
      ...nextDraft,
      values: {
        ...nextDraft.values,
        ...(keepApiKey ? { apiKey: "saved" } : {}),
        ...(keepAuthToken ? { authToken: "saved" } : {}),
      },
    };
    const keepRegion = connection?.status === "connected" && !region && Boolean(connection.credentialId);
    const nextValidationMessage = validateCredentialDraft(validationDraft, keepRegion);
    setValidationMessage(nextValidationMessage);
    if (nextValidationMessage) return null;
    if (connection) return changedDraft;
    if (keepApiKey) return { ...nextDraft, values: { region } };
    return nextDraft;
  }

  async function testCredentials() {
    if (!onTest || !supportsCredentialTest || testResult?.status === "unsupported") return;
    const nextDraft = locallyValidDraft(true);
    if (!nextDraft) return;

    setTestResult({ status: "testing" });
    try {
      const result = connection?.credentialId
        ? await onTest(nextDraft, { credentialId: connection.credentialId })
        : await onTest(nextDraft);
      setTestResult(morse && result.status === "error" ? { ...result, message: connectionError } : result);
    } catch {
      setTestResult({
        status: "error",
        message: morse ? connectionError : "Credentials could not be tested. Check the connection and try again.",
      });
    }
  }

  const [serverMessage, setServerMessage] = useState(message);
  useEffect(() => {
    if (message) {
      setServerMessage(message);
      setValidationMessage(null);
      setTestResult(null);
    }
  }, [message]);

  function toggleEditing() {
    if (editing) { clearSecrets(); setBaseUrl(savedOrigin); }
    clearTestResult();
    setEditing(!editing);
  }

  // Only provider and submission transitions reset the draft. Read the latest
  // saved settings without clearing input on a metadata refresh.
  const resetAfterSubmit = useEffectEvent(() => {
    clearSecrets();
    setTestResult(null);
  });
  const resetProvider = useEffectEvent((next: ServiceProvider) => {
    setProvider(next);
    setRegion(connection?.settings?.region ?? "");
    setBaseUrl(savedOrigin);
    clearSecrets();
    setTestResult(null);
  });
  useEffect(() => { resetProvider(initialProvider); }, [initialProvider]);

  useEffect(() => {
    if (
      status === "success" ||
      status === "conflict" ||
      status === "validation" ||
      status === "error"
    ) {
      resetAfterSubmit();
    }
  }, [status]);

  const testUnavailable = !supportsCredentialTest || testResult?.status === "unsupported";
  const saving = status === "submitting";
  const testing = testResult?.status === "testing";
  const pending = saving || testing;
  const savedPlaceholder = (field: CredentialField) =>
    provider === initialProvider && savedFields.includes(field)
      ? scope ? `Leave blank to keep saved ${credentialLabels[field]}` : "••••••••"
      : undefined;
  const secretFields: CredentialField[] = provider === "twilio"
    ? ["authToken"] : includePublicKey ? ["apiKey", "publicKey"] : ["apiKey"];
  const testSuccess = morse ? "Morse API is reachable."
    : ["zenmux", "inworld", "sarvam", "mistral"].includes(provider)
      ? "Model catalog access verified." : "Credentials tested successfully.";
  const error = validationMessage ?? serverMessage
    ?? (testResult?.status === "error" ? testResult.message : null);
  const feedback = error ? { kind: "error" as const, text: error }
    : testResult?.status === "valid" ? { kind: "success" as const, text: testSuccess }
    : status === "success" ? { kind: "success" as const, text: "Credential stored." } : null;

  function field(value: string, update: (next: string) => void, key?: CredentialField) {
    return {
      value, placeholder: key && savedPlaceholder(key),
      change(next: string) { update(next); clearTestResult(); },
    };
  }
  function changeProvider(next: ServiceProvider) {
    setProvider(next);
    setServiceName(next);
    setBaseUrl("");
    setRegion("");
    clearSecrets();
    clearTestResult();
  }
  function submit() {
    const nextDraft = locallyValidDraft();
    if (!nextDraft) return;
    if (connection && !Object.keys(nextDraft.values).length) onCancel();
    else onSubmit(nextDraft);
  }

  return <ServiceCredentialView
    provider={provider} supportedProvider={supportedProvider} providerLocked={providerLocked}
    options={showProvider ? providers.filter(candidate =>
      candidate.value !== "morse_code_api" || morseProviderEnabled || initialProvider === "morse_code_api") : undefined}
    onProvider={changeProvider} regionOptions={regionOptions} includePublicKey={includePublicKey}
    fields={{
      apiKey: field(apiKey, setApiKey, "apiKey"), publicKey: field(publicKey, setPublicKey, "publicKey"),
      authToken: field(authToken, setAuthToken, "authToken"), accountSid: field(accountSid, setAccountSid, "accountSid"),
      region: field(region, setRegion), serviceName: field(serviceName, setServiceName), baseUrl: field(baseUrl, setBaseUrl),
    }}
    nameLocked={!!bindingName} dialog={!!scope} savedConnection={!!connection}
    hints={connection?.secretHints} savedFields={savedFields} secretFields={secretFields} savedOrigin={savedOrigin}
    editing={editing} toggleEditing={toggleEditing} pending={pending} testing={testing} feedback={feedback}
    testUnavailable={testUnavailable}
    onTest={onTest && !(scope && connection && !connection.credentialId && !editing) ? testCredentials : undefined}
    onCancel={showCancel ? () => { clearSecrets(); onCancel(); } : undefined}
    onSubmit={submit} submitLabel={saving ? submittingLabel : submitLabel}
    beforeActions={beforeActions} sectionActions={sectionActions}
  />;
}

type Field = { value: string; placeholder?: string; change: (next: string) => void };

export function ServiceCredentialView({
  provider, supportedProvider, providerLocked, options, onProvider, regionOptions, includePublicKey = false,
  fields, nameLocked = false, dialog = false, savedConnection = false, hints, savedFields = [], secretFields = [],
  savedOrigin, editing = false, toggleEditing, pending = false, testing = false, feedback, testUnavailable,
  onTest, onCancel, onSubmit, submitLabel, beforeActions, sectionActions,
}: {
  provider: ServiceProvider;
  supportedProvider: boolean;
  providerLocked?: boolean;
  options?: typeof providers;
  onProvider?: (next: ServiceProvider) => void;
  regionOptions?: (typeof credentialRegions)[ServiceProvider];
  includePublicKey?: boolean;
  fields: Record<CredentialField | "region" | "serviceName" | "baseUrl", Field>;
  nameLocked?: boolean;
  dialog?: boolean;
  savedConnection?: boolean;
  hints?: SetupConnection["secretHints"];
  savedFields?: CredentialField[];
  secretFields?: CredentialField[];
  savedOrigin?: string;
  editing?: boolean;
  toggleEditing?: () => void;
  pending?: boolean;
  testing?: boolean;
  feedback?: { kind: "success" | "error"; text: string } | null;
  testUnavailable?: boolean;
  onTest?: () => void;
  onCancel?: () => void;
  onSubmit: () => void;
  submitLabel: string;
  beforeActions?: ReactNode;
  sectionActions?: ReactNode;
}) {
  const morse = provider === "morse_code_api";
  const sectionId = useId();
  const editRef = useRef<HTMLButtonElement>(null);
  const formRef = useRef<HTMLFormElement>(null);
  const fieldsRef = useRef<HTMLDivElement>(null);
  const moveFocus = useRef(false);
  useEffect(() => {
    if (!moveFocus.current) return;
    moveFocus.current = false;
    if (editing) fieldsRef.current?.querySelector("input")?.focus();
    else editRef.current?.focus();
  }, [editing]);

  useEffect(() => {
    if (!dialog) return;
    if (savedConnection) editRef.current?.focus();
    else formRef.current
      ?.querySelector<HTMLElement>("input:not([disabled]):not([readonly]), select:not([disabled])")
      ?.focus();
  }, [dialog, savedConnection]);

  const regionField = regionOptions && (
    <label className="connection-field grid gap-1.5 text-sm font-semibold">
      {provider === "soniox" ? "Project region" : "Region"}
      <select className={credentialInputClass} value={fields.region.value} disabled={pending}
        onChange={event => fields.region.change(event.target.value)}>
        <option value="" disabled>Select a region</option>
        {regionOptions.map(({ value, label }) => <option key={value} value={value}>{label}</option>)}
      </select>
    </label>
  );
  const authTokenField = <label className="connection-field">
    Auth token
    <input className={credentialInputClass} disabled={pending} type="password"
      placeholder={fields.authToken.placeholder} value={fields.authToken.value}
      onChange={event => fields.authToken.change(event.target.value)} />
  </label>;
  const credentials = !supportedProvider ? (
    <p className="connection-error" role="alert">Credential setup is unavailable for this provider.</p>
  ) : morse ? (
    <label className="connection-field grid gap-1.5 text-sm font-semibold">
      Base URL
      <input className={credentialInputClass} type="url" spellCheck={false} autoComplete="url" maxLength={2048}
        placeholder="https://morsecode.vxpipe.com/" value={fields.baseUrl.value} disabled={pending}
        onChange={event => fields.baseUrl.change(event.target.value)} />
    </label>
  ) : provider === "twilio" ? (
    dialog ? authTokenField : <TwilioCredentialFields
      accountSid={fields.accountSid.value} accountSidPlaceholder={fields.accountSid.placeholder}
      onAccountSidChange={fields.accountSid.change}
      authToken={fields.authToken.value} authTokenPlaceholder={fields.authToken.placeholder}
      onAuthTokenChange={fields.authToken.change}
      disabled={pending} />
  ) : provider === "telnyx" ? (
    <TelnyxCredentialFields value={fields.apiKey.value} disabled={pending} placeholder={fields.apiKey.placeholder}
      onChange={fields.apiKey.change}
      showPublicKey={includePublicKey} publicKey={fields.publicKey.value} publicKeyPlaceholder={fields.publicKey.placeholder}
      onPublicKeyChange={fields.publicKey.change} />
  ) : (
    <ApiKeyCredentialFields value={fields.apiKey.value} disabled={pending} placeholder={fields.apiKey.placeholder}
      onChange={fields.apiKey.change} />
  );

  return (
    <form
      aria-label="Credential setup"
      ref={formRef}
      className={dialog ? "connection-form" : "grid gap-4"}
      onSubmit={(event) => {
        event.preventDefault();
        onSubmit();
      }}
    >
      <div className={dialog ? "connection-body" : "grid gap-4"}>
      {provider === "fish_audio" && <label className="connection-field grid gap-1.5 text-sm font-semibold">
        Service name
        <input className={credentialInputClass} value={fields.serviceName.value} readOnly={nameLocked} disabled={pending || nameLocked}
          onChange={event => fields.serviceName.change(event.target.value)} />
      </label>}
      {options ? (
        <label className="grid gap-1.5 text-sm font-semibold">
          Provider
          <select
            className={credentialInputClass}
            disabled={pending || providerLocked}
            onChange={event => onProvider?.(event.target.value as ServiceProvider)}
            value={provider}
          >
            {options.map((candidate) => (
              <option key={candidate.value} value={candidate.value}>
                {candidate.label}
              </option>
            ))}
          </select>
        </label>
      ) : null}
      {dialog ? <>
        <section aria-labelledby={sectionId}>
          <div className="connection-heading">
            <h3 id={sectionId}>{morse ? "Connection" : "Credentials"}</h3>
            <div className="connection-actions">
              {sectionActions}
              {savedConnection && <Button type="button" variant="ghost" disabled={pending}
                data-connection-edit ref={editRef} onClick={() => { moveFocus.current = true; toggleEditing?.(); }}>
                {editing ? "Keep saved" : "Edit"}
              </Button>}
            </div>
          </div>
          {!savedConnection || editing ? <div className="connection-fields" ref={fieldsRef}>{credentials}</div>
            : morse ? <dl className="connection-summary"><div><dt>Base URL</dt><dd>{savedOrigin || "Not configured"}</dd></div></dl>
            : <CredentialSummary fields={secretFields} saved={savedFields} hints={hints} />}
        </section>
        {regionField}
        {provider === "twilio" && <label className="connection-field">
          Account SID
          <input className={credentialInputClass} value={fields.accountSid.value} type="text" spellCheck={false} disabled={pending}
            onChange={event => fields.accountSid.change(event.target.value)} />
        </label>}
      </> : <>{regionField}{credentials}</>}
      {beforeActions}
      {!dialog && <ConnectionMessage message={feedback} />}
      </div>
      {dialog && <ConnectionMessage message={feedback} />}
      <div className={dialog ? "connection-footer" : "setup-credential-actions"} role="group" aria-label="Credential actions">
        {testUnavailable ? <UnsupportedCredentialTestButton connection={morse} />
          : <CredentialTestButton testing={testing} connection={morse}
            disabled={pending || !onTest}
            className="mr-auto" onClick={() => onTest?.()} />}
        <span className="sr-only" aria-live="polite">
          {testing ? (morse ? "Testing connection…" : "Testing credentials…") : ""}
        </span>
        {onCancel ? (
          <Button
            disabled={pending}
            onClick={onCancel}
            type="button"
            variant="ghost"
          >
            Cancel
          </Button>
        ) : null}
        <Button variant="primary" disabled={pending || !supportedProvider} type="submit">
          {submitLabel}
        </Button>
      </div>
    </form>
  );
}
