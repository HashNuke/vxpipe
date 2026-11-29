import { useEffect, useState, type ReactNode } from "react";

import { CircleAlert } from "lucide-react";
import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "./components/ui/tooltip";

import { Button } from "./Button";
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
  providerLocked = false,
  showCancel = true,
  showProvider = true,
  showTelnyxPublicKey = false,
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
}: {
  initialProvider?: ServiceProvider;
  providerLocked?: boolean;
  showCancel?: boolean;
  showProvider?: boolean;
  showTelnyxPublicKey?: boolean;
  status: CredentialSetupStatus;
  submitLabel?: string;
  submittingLabel?: string;
  message?: string;
  onCancel: () => void;
  onSubmit: (draft: CredentialDraft) => void;
  onTest?: (draft: CredentialDraft) => Promise<CredentialTestResult>;
  beforeActions?: ReactNode;
  bindingName?: string;
  savedFields?: CredentialField[];
}) {
  const [provider, setProvider] = useState<ServiceProvider>(initialProvider);
  const [region, setRegion] = useState("");
  const [serviceName, setServiceName] = useState(bindingName ?? initialProvider);
  const [apiKey, setApiKey] = useState("");
  const [publicKey, setPublicKey] = useState("");
  const supportedProvider =
    apiKeyProviders.has(provider) || provider === "telnyx" || provider === "twilio";
  const supportsCredentialTest = supportedProvider && !credentialTestUnavailableProviders.has(provider);
  const morse = provider === "morse_code_api";
  const connectionError = "Morse API could not be reached. Check the configured endpoint and try again.";
  const includePublicKey = provider === "telnyx" && showTelnyxPublicKey;
  const [accountSid, setAccountSid] = useState("");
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
    setAccountSid("");
    setAuthToken("");
  }

  function clearTestResult() {
    setTestResult(null);
  }

  function draft(): CredentialDraft {
    return {
      provider,
      ...(provider === "zenmux" || provider === "soniox" || provider === "inworld" || provider === "sarvam" || provider === "mistral" || provider === "minimax" || provider === "fish_audio" ? { name: provider === "minimax" || provider === "fish_audio" ? serviceName.trim() : serviceName } : {}),
      values:
        provider === "twilio"
          ? { accountSid, authToken }
          : {
              apiKey,
              ...(provider === "soniox" ? {region} : {}),
              ...(includePublicKey && publicKey.trim()
                ? { publicKey: publicKey.trim() }
                : {}),
            },
    };
  }

  function locallyValidDraft(allowSavedKey = false) {
    if (provider === "fish_audio" && !serviceName.trim()) {
      setValidationMessage("Enter a service name.");
      return null;
    }
    if (!supportedProvider) return null;
    const nextDraft = draft();
    const retainKey = allowSavedKey && provider === "soniox" && !apiKey && savedFields.includes("apiKey");
    const nextValidationMessage = validateCredentialDraft(retainKey ? { ...nextDraft, values: { apiKey: "saved", region } } : nextDraft);
    setValidationMessage(nextValidationMessage);
    return nextValidationMessage ? null : nextDraft;
  }

  async function testCredentials() {
    if (!onTest || !supportsCredentialTest || testResult?.status === "unsupported") return;
    const nextDraft = locallyValidDraft();
    if (!nextDraft) return;

    setTestResult({ status: "testing" });
    try {
      const result = await onTest(nextDraft);
      setTestResult(morse && result.status === "error" ? { ...result, message: connectionError } : result);
    } catch {
      setTestResult({
        status: "error",
        message: morse ? connectionError : "Credentials could not be tested. Check the connection and try again.",
      });
    }
  }

  useEffect(() => {
    setProvider(initialProvider);
    clearSecrets();
    clearTestResult();
  }, [initialProvider]);

  useEffect(() => {
    if (
      status === "success" ||
      status === "conflict" ||
      status === "validation" ||
      status === "error"
    ) {
      clearSecrets();
      clearTestResult();
    }
  }, [status]);

  const testUnavailable = !supportsCredentialTest || testResult?.status === "unsupported";
  const saving = status === "submitting";
  const testing = testResult?.status === "testing";
  const pending = saving || testing;
  const savedPlaceholder = (field: CredentialField) =>
    provider === initialProvider && savedFields.includes(field)
      ? "••••••••"
      : undefined;
  return (
    <form
      aria-label="Credential setup"
      className="grid gap-4"
      onSubmit={(event) => {
        event.preventDefault();
        const nextDraft = locallyValidDraft(true);
        if (nextDraft) onSubmit(nextDraft);
      }}
    >
      {(provider === "zenmux" || provider === "inworld" || provider === "sarvam" || provider === "mistral" || provider === "minimax" || provider === "fish_audio") && <label className="grid gap-1.5 text-sm font-semibold">
        Service name
        <input className={credentialInputClass} value={serviceName} readOnly={!!bindingName} disabled={pending || (provider === "fish_audio" && !!bindingName)}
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
              clearSecrets();
              clearTestResult();
            }}
            value={provider}
          >
            {providers.map((candidate) => (
              <option key={candidate.value} value={candidate.value}>
                {candidate.label}
              </option>
            ))}
          </select>
        </label>
      ) : null}
      {provider === "soniox" && <>
        <label className="grid gap-1">Service name
          <input className={credentialInputClass} required pattern="[a-zA-Z0-9][a-zA-Z0-9_\-]{0,127}" value={serviceName} disabled={pending || !!bindingName} onChange={event => setServiceName(event.target.value)} />
        </label>
        <label className="grid gap-1">Project region
          <select className={credentialInputClass} required value={region} disabled={pending} onChange={event => {setRegion(event.target.value); clearTestResult();}}>
            <option value="">Select project region</option>
            <option value="us">United States</option><option value="eu">European Union</option>
            <option value="jp">Japan</option><option value="in">India</option>
          </select>
        </label>
      </>}
      {!supportedProvider ? (
        <p className="text-sm text-[var(--admin-red)]" role="alert">
          Credential setup is unavailable for this provider.
        </p>
      ) : provider === "twilio" ? (
        <TwilioCredentialFields
          accountSid={accountSid}
          onAccountSidChange={(value) => {
            setAccountSid(value);
            clearTestResult();
          }}
          accountSidPlaceholder={savedPlaceholder("accountSid")}
          authToken={authToken}
          onAuthTokenChange={(value) => {
            setAuthToken(value);
            clearTestResult();
          }}
          authTokenPlaceholder={savedPlaceholder("authToken")}
          disabled={pending}
        />
      ) : provider === "telnyx" ? (
        <TelnyxCredentialFields
          value={apiKey}
          onChange={(value) => {
            setApiKey(value);
            clearTestResult();
          }}
          disabled={pending}
          placeholder={savedPlaceholder("apiKey")}
          showPublicKey={includePublicKey}
          publicKey={publicKey}
          onPublicKeyChange={(value) => {
            setPublicKey(value);
            clearTestResult();
          }}
          publicKeyPlaceholder={savedPlaceholder("publicKey")}
        />
      ) : (
        <ApiKeyCredentialFields
          label={provider === "inworld" ? "Base64 API credential" : provider === "sarvam" ? "API subscription key" : "API key"}
          value={apiKey}
          onChange={(value) => {
            setApiKey(value);
            clearTestResult();
          }}
          disabled={pending}
          placeholder={savedPlaceholder("apiKey")}
        />
      )}
      {provider === "inworld" && <p className="text-sm text-[var(--admin-muted)]">Paste the complete Base64 credential copied from Inworld Portal.</p>}
      {provider === "sarvam" && <p className="text-sm text-[var(--admin-muted)]">Use an API subscription key from the <a className="underline" href="https://dashboard.sarvam.ai/" target="_blank" rel="noreferrer">Sarvam dashboard</a>.</p>}
      {provider === "zenmux" && <p className="text-sm text-[var(--admin-muted)]">Use a key with access to your selected chat or speech model. ZenMux uses the language of the input text.</p>}
      {provider === "assemblyai" && <p className="text-sm text-[var(--admin-muted)]">US region</p>}
      {provider === "minimax" && <p className="text-sm text-[var(--admin-muted)]">Use an international platform API key for api.minimax.io.</p>}
      {morse ? (
        <p className="text-sm text-[var(--admin-muted)]">
          Choose any nonempty compatibility key. MorseCodeApiTTS produces Morse tones;
          MorseCodeApiSTT recognizes Morse tones. Human speech is not supported.
          The connection test checks the configured server.
        </p>
      ) : null}
      {validationMessage ? (
        <p className="text-sm text-[var(--admin-red)]" role="alert">
          {validationMessage}
        </p>
      ) : null}
      {message ? (
        <p className="text-sm text-[var(--admin-red)]" role="alert">
          {message}
        </p>
      ) : null}
      {testResult?.status === "valid" ? (
        <p className="text-sm text-[var(--admin-green)]" role="status">
          {morse ? "Morse API is reachable." : (provider === "zenmux" || provider === "inworld" || provider === "sarvam" || provider === "mistral") ? "Model catalog access verified." : "Credentials tested successfully."}
        </p>
      ) : null}
      {testResult?.status === "error" ? (
        <p className="text-sm text-[var(--admin-red)]" role="alert">
          {testResult.message}
        </p>
      ) : null}
      {status === "success" ? (
        <p className="text-sm text-[var(--admin-green)]" role="status">
          Credential stored.
        </p>
      ) : null}
      {beforeActions}
      <div className="setup-credential-actions" role="group" aria-label="Credential actions">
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
        <TooltipProvider>
          <Tooltip>
            <TooltipTrigger asChild>
              <Button
                aria-label={testing ? (morse ? "Testing connection" : "Testing credentials") : (morse ? "Test connection" : "Test credentials")}
                disabled={pending || (!onTest && !testUnavailable)}
                aria-disabled={testUnavailable || undefined}
                className={testUnavailable ? "cursor-not-allowed text-[var(--admin-muted)]" : undefined}
                onClick={() => void testCredentials()}
                type="button"
                variant="ghost"
              >
                {testUnavailable ? <CircleAlert aria-hidden="true" size={16} className="text-[var(--admin-red)]" /> : null}
                {testing ? (
                  "Testing…"
                ) : (
                  <>
                    <span className="setup-test-full">{morse ? "Test connection" : "Test credentials"}</span>
                    <span aria-hidden="true" className="setup-test-short">Test</span>
                  </>
                )}
              </Button>
            </TooltipTrigger>
            {testUnavailable ? (
              <TooltipContent className="setup-service-tooltip" side="top" sideOffset={8}>
                Credential testing is unavailable for this provider.
              </TooltipContent>
            ) : null}
          </Tooltip>
        </TooltipProvider>
        <Button disabled={pending || !supportedProvider} type="submit">
          {saving ? submittingLabel : submitLabel}
        </Button>
      </div>
    </form>
  );
}
