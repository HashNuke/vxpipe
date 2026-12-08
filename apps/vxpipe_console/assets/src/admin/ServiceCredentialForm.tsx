import { ConnectionMessage, CredentialSummary, credentialLabels } from "./ConnectionDetails";
import type { SetupConnection, SetupServiceScope } from "./setupCatalog";
import { useEffect, useId, useRef, useState, type ReactNode } from "react";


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
  const sectionId = useId();
  const editRef = useRef<HTMLButtonElement>(null);
  const formRef = useRef<HTMLFormElement>(null);
  const fieldsRef = useRef<HTMLDivElement>(null);
  const moveFocus = useRef(false);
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

  useEffect(() => {
    if (!moveFocus.current) return;
    moveFocus.current = false;
    if (editing) fieldsRef.current?.querySelector("input")?.focus();
    else editRef.current?.focus();
  }, [editing]);

  const dialog = Boolean(scope);
  const savedConnection = Boolean(connection);
  useEffect(() => {
    if (!dialog) return;
    if (savedConnection) editRef.current?.focus();
    else formRef.current
      ?.querySelector<HTMLElement>("input:not([disabled]):not([readonly]), select:not([disabled])")
      ?.focus();
  }, [dialog, savedConnection]);

  function toggleEditing() {
    if (editing) { clearSecrets(); setBaseUrl(savedOrigin); }
    clearTestResult();
    moveFocus.current = true;
    setEditing(!editing);
  }

  useEffect(() => {
    setProvider(initialProvider);
    setRegion(connection?.settings?.region ?? "");
    setBaseUrl(savedOrigin);
    clearSecrets();
    setTestResult(null);
  }, [initialProvider]);

  useEffect(() => {
    if (
      status === "success" ||
      status === "conflict" ||
      status === "validation" ||
      status === "error"
    ) {
      clearSecrets();
      setTestResult(null);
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

  const regionField = regionOptions && (
    <label className="connection-field grid gap-1.5 text-sm font-semibold">
      {provider === "soniox" ? "Project region" : "Region"}
      <select className={credentialInputClass} value={region} disabled={pending}
        onChange={event => { setRegion(event.target.value); clearTestResult(); }}>
        <option value="" disabled>Select a region</option>
        {regionOptions.map(({ value, label }) => <option key={value} value={value}>{label}</option>)}
      </select>
    </label>
  );
  const authTokenField = <label className="connection-field">
    Auth token
    <input className={credentialInputClass} disabled={pending} type="password"
      placeholder={savedPlaceholder("authToken")} value={authToken}
      onChange={event => { setAuthToken(event.target.value); clearTestResult(); }} />
  </label>;
  const credentials = !supportedProvider ? (
    <p className="connection-error" role="alert">Credential setup is unavailable for this provider.</p>
  ) : morse ? (
    <label className="connection-field grid gap-1.5 text-sm font-semibold">
      Base URL
      <input className={credentialInputClass} type="url" spellCheck={false} autoComplete="url" maxLength={2048}
        placeholder="https://morsecode.vxpipe.com/" value={baseUrl} disabled={pending}
        onChange={event => { setBaseUrl(event.target.value); clearTestResult(); }} />
    </label>
  ) : provider === "twilio" ? (
    scope ? authTokenField : <TwilioCredentialFields
      accountSid={accountSid} accountSidPlaceholder={savedPlaceholder("accountSid")}
      onAccountSidChange={value => { setAccountSid(value); clearTestResult(); }}
      authToken={authToken} authTokenPlaceholder={savedPlaceholder("authToken")}
      onAuthTokenChange={value => { setAuthToken(value); clearTestResult(); }}
      disabled={pending} />
  ) : provider === "telnyx" ? (
    <TelnyxCredentialFields value={apiKey} disabled={pending} placeholder={savedPlaceholder("apiKey")}
      onChange={value => { setApiKey(value); clearTestResult(); }}
      showPublicKey={includePublicKey} publicKey={publicKey} publicKeyPlaceholder={savedPlaceholder("publicKey")}
      onPublicKeyChange={value => { setPublicKey(value); clearTestResult(); }} />
  ) : (
    <ApiKeyCredentialFields value={apiKey} disabled={pending} placeholder={savedPlaceholder("apiKey")}
      onChange={value => { setApiKey(value); clearTestResult(); }} />
  );

  return (
    <form
      aria-label="Credential setup"
      ref={formRef}
      className={scope ? "connection-form" : "grid gap-4"}
      onSubmit={(event) => {
        event.preventDefault();
        const nextDraft = locallyValidDraft();
        if (!nextDraft) return;
        if (connection && !Object.keys(nextDraft.values).length) onCancel();
        else onSubmit(nextDraft);
      }}
    >
      <div className={scope ? "connection-body" : "grid gap-4"}>
      {provider === "fish_audio" && <label className="connection-field grid gap-1.5 text-sm font-semibold">
        Service name
        <input className={credentialInputClass} value={serviceName} readOnly={!!bindingName} disabled={pending || !!bindingName}
          onChange={event => { setServiceName(event.target.value); clearTestResult(); }} />
      </label>}
      {showProvider ? (
        <label className="grid gap-1.5 text-sm font-semibold">
          Provider
          <select
            className={credentialInputClass}
            disabled={pending || providerLocked}
            onChange={(event) => {
              setProvider(event.target.value as ServiceProvider);
              setServiceName(event.target.value);
              setBaseUrl("");
              setRegion("");
              clearSecrets();
              clearTestResult();
            }}
            value={provider}
          >
            {providers.filter(candidate => candidate.value !== "morse_code_api" || morseProviderEnabled || initialProvider === "morse_code_api").map((candidate) => (
              <option key={candidate.value} value={candidate.value}>
                {candidate.label}
              </option>
            ))}
          </select>
        </label>
      ) : null}
      {scope ? <>
        <section aria-labelledby={sectionId}>
          <div className="connection-heading">
            <h3 id={sectionId}>{morse ? "Connection" : "Credentials"}</h3>
            <div className="connection-actions">
              {sectionActions}
              {connection && <Button type="button" variant="ghost" disabled={pending}
                data-connection-edit ref={editRef} onClick={toggleEditing}>
                {editing ? "Keep saved" : "Edit"}
              </Button>}
            </div>
          </div>
          {!connection || editing ? <div className="connection-fields" ref={fieldsRef}>{credentials}</div>
            : morse ? <dl className="connection-summary"><div><dt>Base URL</dt><dd>{savedOrigin || "Not configured"}</dd></div></dl>
            : <CredentialSummary fields={secretFields} saved={savedFields} hints={connection.secretHints} />}
        </section>
        {regionField}
        {provider === "twilio" && <label className="connection-field">
          Account SID
          <input className={credentialInputClass} value={accountSid} type="text" spellCheck={false} disabled={pending}
            onChange={event => { setAccountSid(event.target.value); clearTestResult(); }} />
        </label>}
      </> : <>{regionField}{credentials}</>}
      {beforeActions}
      {!scope && <ConnectionMessage message={feedback} />}
      </div>
      {scope && <ConnectionMessage message={feedback} />}
      <div className={scope ? "connection-footer" : "setup-credential-actions"} role="group" aria-label="Credential actions">
        {testUnavailable ? <UnsupportedCredentialTestButton connection={morse} />
          : <CredentialTestButton testing={testing} connection={morse}
            disabled={pending || !onTest || Boolean(scope && connection && !connection.credentialId && !editing)}
            className="mr-auto" onClick={() => void testCredentials()} />}
        <span className="sr-only" aria-live="polite">
          {testing ? (morse ? "Testing connection…" : "Testing credentials…") : ""}
        </span>
        {showCancel ? (
          <Button
            disabled={pending}
            onClick={() => {
              clearSecrets();
              onCancel();
            }}
            type="button"
            variant="ghost"
          >
            Cancel
          </Button>
        ) : null}
        <Button variant="primary" disabled={pending || !supportedProvider} type="submit">
          {saving ? submittingLabel : submitLabel}
        </Button>
      </div>
    </form>
  );
}
