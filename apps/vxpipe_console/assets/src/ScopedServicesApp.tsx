import type { BreadcrumbItem } from "./admin/Breadcrumbs";
import { useEffect, useRef, useState, type ReactNode } from "react";
import { ConnectionLoadingDialog } from "./admin/ConnectionLoadingDialog";
import { RemoveCredentialsDialog } from "./admin/RemoveCredentialsDialog";
import { AdminShell } from "./admin/AdminShell";
import { TelnyxConnectionModal } from "./admin/TelnyxConnectionModal";
import { Button } from "./admin/Button";
import { PageNotice } from "./admin/PageNotice";
import { PageToast } from "./admin/PageToast";
import {
  ServiceSetupModal,
  type ServiceModalState,
} from "./admin/ServiceSetupModal";
import { TenantSetupPage } from "./admin/TenantSetupPage";
import {
  parseBindingDirectory,
  type BindingDirectory,
} from "./admin/serviceBindingsApi";
import {
  installedSetupProviders,
  setupProvider,
  voiceSetupReady,
  type SetupProviderId,
  type SetupServiceScope,
} from "./admin/setupCatalog";
import {
  credentialRequest,
  testCredentialRequest,
} from "./admin/credentialApi";
import type {
  CredentialDraft,
  CredentialTestResult,
} from "./admin/serviceTypes";

type Fetch = (
  input: RequestInfo | URL,
  init?: RequestInit,
) => Promise<Response>;
type NativeAction = { provider: SetupProviderId; bindingName?: string; operation: "manage" | "remove" };
type Modal = ServiceModalState & { bindingName?: string };
type CredentialRemoval = { provider: SetupProviderId; name: string; credentialId: string };
const defaultFetch: Fetch = (input, init) => window.fetch(input, init);
const sessionExpired = () => window.location.assign("/auth/login");
const backendNamedProviders = new Set(["inworld", "sarvam", "mistral", "soniox", "minimax"]);

function credentialName(draft: CredentialDraft, bindingName?: string) {
  return bindingName ?? draft.name ?? (backendNamedProviders.has(draft.provider) ? undefined : draft.provider);
}

type InventoryProps = {
  directory: BindingDirectory | null;
  revision: number;
  onManage: (provider: SetupProviderId, bindingName?: string) => void;
  onRemove: (provider: SetupProviderId, bindingName: string) => void;
  removingProvider: SetupProviderId | null;
};

// Keep the component identity stable when its rendering callback changes with navigation.
function InventoryPresentation({ render, ...props }: InventoryProps & { render: (props: InventoryProps) => ReactNode }) {
  return render(props);
}

export function ScopedServicesApp({
  scope,
  csrfToken,
  fetchImpl = defaultFetch,
  onSessionExpired = sessionExpired,
  onNavigate,
  headerActions,
  accessDenied = false,
  canEdit = true,
  canEditApplications = canEdit,
  renderInventory,
  inline = false,
  onConnectionsChanged,
}: {
  scope: SetupServiceScope;
  csrfToken: string;
  fetchImpl?: Fetch;
  onSessionExpired?: () => void;
  onNavigate: (path: string) => void;
  headerActions?: ReactNode;
  /**
   * Derived from the server principal (platform_services.read). Hides the
   * directory and its mutations when the viewer cannot read it; the backend
   * still enforces direct requests.
   */
  accessDenied?: boolean;
  canEdit?: boolean;
  canEditApplications?: boolean;
  inline?: boolean;
  onConnectionsChanged?: () => void;
  renderInventory?: (props: InventoryProps) => ReactNode;
}) {
  const Inventory = renderInventory;
  const hasInventory = Boolean(Inventory);
  const [directory, setDirectory] = useState<BindingDirectory | null>(null);
  const [phase, setPhase] = useState<"loading" | "ready" | "unavailable">(
    "loading",
  );
  const [modal, setModal] = useState<Modal | null>(null);
  const [retry, setRetry] = useState(0);
  const [notice, setNotice] = useState<{ message: string; kind: "success" | "error" } | null>(null);
  const [removal, setRemoval] = useState<CredentialRemoval | null>(null);
  const [removingProvider, setRemovingProvider] = useState<SetupProviderId | null>(null);
  const saving = useRef<AbortController | null>(null);
  const nativeDetails = useRef<AbortController | null>(null);
  const [loadingNative, setLoadingNative] = useState<NativeAction | null>(null);
  const loadingEditor = loadingNative?.operation === "manage";
  const dialogOpen = modal !== null || loadingEditor || removal !== null;
  const trigger = useRef<HTMLElement | null>(null);
  const main = useRef<HTMLElement | null>(null);
  const tenantKey = scope.kind === "tenant" ? scope.tenantKey : null;
  const prefix =
    tenantKey === null
      ? "/api/platform"
      : `/api/tenants/${encodeURIComponent(tenantKey)}`;
  const directoryUrl = `${prefix}/${tenantKey === null ? "services" : "service-bindings"}`;

  useEffect(() => {
    const controller = new AbortController();
    setPhase("loading");
    setDirectory(null);
    setLoadingNative(null);
    if (hasInventory) {
      setPhase("ready");
      return () => { nativeDetails.current?.abort(); saving.current?.abort(); };
    }
    fetchImpl(directoryUrl, {
      credentials: "same-origin",
      headers: { accept: "application/json" },
      signal: controller.signal,
    })
      .then(async (response) => {
        if (controller.signal.aborted) return;
        if (response.status === 401) onSessionExpired();
        if (!response.ok) throw new Error("unavailable");
        const next = parseBindingDirectory(
          await response.json(),
          tenantKey === null
            ? { kind: "platform" }
            : { kind: "tenant", tenantKey, tenantName: "" },
        );
        if (!controller.signal.aborted) {
          setDirectory(next);
          setPhase("ready");
        }
      })
      .catch(() => {
        if (!controller.signal.aborted) setPhase("unavailable");
      });
    return () => {
      controller.abort();
      nativeDetails.current?.abort();
      saving.current?.abort();
    };
  }, [directoryUrl, tenantKey, fetchImpl, onSessionExpired, retry, hasInventory]);

  async function withNativeSettings(target: NativeAction, action: (settings: BindingDirectory) => void | Promise<void>) {
    if ((!canEdit && !canEditApplications) || accessDenied || modal || removal || saving.current || nativeDetails.current) return;
    const controller = new AbortController();
    nativeDetails.current = controller;
    trigger.current = document.activeElement as HTMLElement;
    setLoadingNative(target);
    setNotice(null);
    try {
      // Only this connection's binding and provider catalog; the page already shows the rest.
      const bindingName = target.bindingName ?? target.provider;
      const response = await fetchImpl(`${directoryUrl}/${encodeURIComponent(target.provider)}/${encodeURIComponent(bindingName)}`, {
        credentials: "same-origin", headers: { accept: "application/json" }, signal: controller.signal,
      });
      if (controller.signal.aborted) return;
      if (response.status === 401) onSessionExpired();
      if (!response.ok) throw new Error("unavailable");
      const next = parseBindingDirectory(await response.json(), scope);
      if (controller.signal.aborted) return;
      setDirectory(next);
      await action(next);
    } catch {
      if (!controller.signal.aborted) setNotice({ kind: "error", message: "Integration settings could not be loaded. Try the action again." });
    } finally {
      if (nativeDetails.current === controller) nativeDetails.current = null;
      if (!controller.signal.aborted) setLoadingNative(null);
    }
  }

  function open(next: Modal) {
    const applicationEditor = next.provider === "telnyx" && (!next.bindingName || next.bindingName === "telnyx");
    if ((!canEdit && !(applicationEditor && canEditApplications)) || accessDenied || removal || saving.current) return;
    if (!nativeDetails.current) trigger.current = document.activeElement as HTMLElement;
    setModal(next);
    setNotice(null);
  }
  function close() {
    if (saving.current) return;
    nativeDetails.current?.abort();
    nativeDetails.current = null;
    setLoadingNative(null);
    setModal(null);
    setRemoval(null);
    requestAnimationFrame(() => trigger.current?.focus());
  }

  async function save(draft: CredentialDraft) {
    if (!canEdit || !modal || saving.current || !directory) return;
    const name = credentialName(draft, modal.bindingName);
    const bindingName = name ?? draft.provider;
    const existing = directory.bindings.find(
      (binding) => binding.provider === draft.provider && binding.name === bindingName,
    );
    if (draft.provider === "fish_audio" && draft.name && !modal.bindingName && draft.name !== draft.provider && existing) {
      setModal({ ...modal, status: "error", message: "A service with this name already exists. Open it to edit its credentials." });
      return;
    }
    const editingExisting = bindingName === (modal.bindingName ?? draft.provider) ? existing : undefined;
    if (tenantKey && editingExisting?.source === "platform" && !modal.overriding)
      return;
    const credentialId = tenantKey
      ? editingExisting?.source === "tenant"
        ? editingExisting.credentialId
        : null
      : editingExisting?.credentialId;
    await mutate(
      `${prefix}/credentials${credentialId ? `/${encodeURIComponent(credentialId)}` : ""}`,
      credentialId ? "PATCH" : "POST",
      credentialRequest(draft, name),
      "credentials",
    );
  }

  async function testCredentials(
    draft: CredentialDraft,
    context?: { credentialId: string },
  ): Promise<CredentialTestResult> {
    if (!modal || saving.current) {
      return {
        status: "error",
        message: "Credentials could not be tested. Try again.",
      };
    }

    const controller = new AbortController();
    const name = credentialName(draft, modal.bindingName);
    saving.current = controller;
    setModal({ ...modal, status: "testing", message: undefined });

    try {
      return await testCredentialRequest(
        `${prefix}/credentials${context ? `/${encodeURIComponent(context.credentialId)}` : ""}/test`,
        draft,
        name,
        csrfToken,
        fetchImpl,
        onSessionExpired,
        controller.signal,
        Boolean(context),
      );
    } finally {
      if (saving.current === controller) {
        saving.current = null;
        setModal((current) =>
          current?.status === "testing"
            ? { ...current, status: "idle" }
            : current,
        );
      }
    }
  }

  async function usePlatformService() {
    if (!modal?.provider || saving.current || !directory) return;
    const name = modal.bindingName ?? modal.provider;
    const selected = directory.bindings.find(
      (binding) => binding.provider === modal.provider && binding.name === name,
    );
    if (!selected?.credentialId || (tenantKey && selected.source !== "tenant"))
      return;
    await mutate(
      `${prefix}/credentials/${encodeURIComponent(selected.credentialId)}`,
      "DELETE",
      undefined,
      "removal",
    );
  }

  function requestRemoval(provider: SetupProviderId, bindingName: string = provider, settings = directory) {
    if (!canEdit || accessDenied || modal || removal || saving.current || !settings) return;
    const selected = settings.bindings.find(
      (binding) => binding.provider === provider && binding.name === bindingName,
    );
    if (!selected?.credentialId || (tenantKey && selected.source !== "tenant"))
      return;
    if (!nativeDetails.current) trigger.current = document.activeElement as HTMLElement;
    setNotice(null);
    setRemoval({ provider, name: selected.name, credentialId: selected.credentialId });
  }

  async function confirmRemoval() {
    if (!removal || !canEdit || accessDenied) return;
    await mutate(
      `${prefix}/credentials/${encodeURIComponent(removal.credentialId)}`,
      "DELETE",
      undefined,
      "removal",
      removal.provider,
    );
  }

  async function mutate(
    url: string,
    method: string,
    body: object | undefined,
    operation: "credentials" | "removal",
    cardProvider?: SetupProviderId,
  ) {
    if ((!modal && !cardProvider) || saving.current) return;
    const activeModal = modal;
    const controller = new AbortController();
    saving.current = controller;
    if (cardProvider) setRemovingProvider(cardProvider);
    else if (activeModal)
      setModal({ ...activeModal, status: "submitting", operation, message: undefined });
    let stored = false;
    try {
      const response = await fetchImpl(url, {
        method,
        credentials: "same-origin",
        signal: controller.signal,
        headers: {
          "content-type": "application/json",
          accept: "application/json",
          "x-csrf-token": csrfToken,
        },
        body: JSON.stringify(body),
      });
      if (controller.signal.aborted) return;
      if (response.status === 401) {
        onSessionExpired();
        throw new Error("Your session expired. Sign in again.");
      }
      if (!response.ok)
        throw new Error(
          operation === "removal"
            ? response.status === 409
              ? "This credential is used by a telephony service. Remove that service before removing its credentials."
              : "Credentials could not be removed. Check the connection and try again."
            : response.status === 409
              ? "This binding already exists. Close this form and reload to edit it."
              : response.status === 422
                ? "The credentials were rejected. Check them and try again."
                : "Credentials could not be saved. Check the connection and try again.",
        );
      stored = true;
      if (Inventory) {
        onConnectionsChanged?.();
        setDirectory(null);
        setRetry(value => value + 1);
        if (activeModal) setModal(null);
        setNotice({ message: operation === "removal" ? "Credentials removed." : "Service saved.", kind: "success" });
        requestAnimationFrame(() => cardProvider ? main.current?.focus() : trigger.current?.focus());
        return;
      }
      const reloaded = await fetchImpl(directoryUrl, {
        credentials: "same-origin",
        headers: { accept: "application/json" },
        signal: controller.signal,
      });
      if (controller.signal.aborted) return;
      if (reloaded.status === 401) onSessionExpired();
      if (!reloaded.ok) throw new Error("reload unavailable");
      const next = parseBindingDirectory(await reloaded.json(), scope);
      if (controller.signal.aborted) return;
      setDirectory(next);
      if (activeModal) setModal(null);
      setNotice({
        message: operation === "removal" ? "Credentials removed." : "Service saved.",
        kind: "success",
      });
      requestAnimationFrame(() =>
        cardProvider ? main.current?.focus() : trigger.current?.focus(),
      );
    } catch (error) {
      if (controller.signal.aborted) return;
      if (stored) {
        if (activeModal) setModal(null);
        setPhase("unavailable");
        setNotice({
          message: operation === "removal"
            ? "Credentials removed. Retry to load the current state."
            : "Service saved. Retry to load its current state.",
          kind: "error",
        });
      } else {
        const message =
          error instanceof Error
            ? error.message
            : "Credentials could not be saved. Try again.";
        if (cardProvider) setNotice({ message, kind: "error" });
        else if (activeModal) setModal({ ...activeModal, status: "error", message });
      }
    } finally {
      if (saving.current === controller) saving.current = null;
      if (cardProvider && !controller.signal.aborted) {
        setRemovingProvider(null);
        setRemoval(null);
        if (!stored) requestAnimationFrame(() => trigger.current?.focus());
      }
    }
  }

  const tenant = directory?.tenant ?? {
    key: tenantKey ?? "",
    name: scope.kind === "tenant" ? scope.tenantName : "Platform",
  };
  const bindings = directory?.bindings ?? [];
  const primary = bindings.filter(
    (binding) => binding.name === binding.provider,
  );
  const providers = directory
    ? installedSetupProviders(directory.providerCapabilities, directory.modelCatalog)
    : [];
  const named = bindings.filter((binding) => binding.name !== binding.provider);
  const selected = modal?.provider
    ? bindings.find(
        (binding) =>
          binding.provider === modal.provider &&
          binding.name === (modal.bindingName ?? modal.provider),
      )
    : undefined;
  const platformConnections = bindings.filter(
    (binding) => binding.platformAvailable,
  );
  const overlay = removal ? <RemoveCredentialsDialog
        providerName={setupProvider(removal.provider)?.name ?? removal.provider}
        bindingName={removal.name}
        removing={removingProvider !== null}
        onClose={close}
        onRemove={() => void confirmRemoval()}
      /> : modal?.provider === "telnyx" && (!modal.bindingName || modal.bindingName === "telnyx") ? (
        <TelnyxConnectionModal scope={scope} csrfToken={csrfToken} fetchImpl={fetchImpl} onClose={close} onTest={testCredentials}
          canEditCredentials={canEdit} canEditApplication={canEditApplications}
          onSessionExpired={onSessionExpired} onSaved={() => {
            setModal(null); setRetry(value => value + 1); onConnectionsChanged?.();
            setNotice({ kind: "success", message: "Telnyx connection saved." });
            requestAnimationFrame(() => trigger.current?.focus());
          }} />
      ) : modal ? (
        <ServiceSetupModal
          state={modal}
          scope={tenantKey ? { kind: "tenant", tenantKey, tenantName: tenant.name } : scope}
          providers={providers}
          connections={selected ? [selected] : []}
          platformConnections={platformConnections.filter(
            (binding) => binding.name === (modal.bindingName ?? modal.provider),
          )}
          webhookUrls={directory?.webhookUrls}
          bindingName={modal.bindingName}
          onClose={close}
          onSubmit={save}
          onTest={testCredentials}
          onSelect={(provider) => {
            if (!saving.current)
              setModal({
                ...modal,
                provider,
                overriding: false,
                operation: undefined,
                bindingName: undefined,
                status: "idle",
                message: undefined,
              });
          }}
          onManagePlatform={() => onNavigate("/admin/platform/services")}
          onOverride={
            tenantKey
              ? () => {
                  if (!saving.current)
                    setModal({
                      ...modal,
                      overriding: true,
                      status: "idle",
                      message: undefined,
                    });
                }
              : undefined
          }
          onUsePlatform={tenantKey ? usePlatformService : undefined}
        />
      ) : loadingEditor && loadingNative ? (
        <ConnectionLoadingDialog provider={loadingNative.provider}
          scope={tenantKey ? { kind: "tenant", tenantKey, tenantName: tenant.name } : scope} onClose={close} />
      ) : null;
  return (
    <ScopedServicesView
      inline={inline} dialogOpen={dialogOpen} loading={phase === "loading"} denied={accessDenied}
      onMain={element => { main.current = element; }} overlay={overlay}
      notice={notice ? { ...notice, onDismiss: () => setNotice(null) } : undefined}
      bindings={!renderInventory && canEdit && phase === "ready" ? named.map(binding => ({
        id: `${binding.provider}:${binding.name}`,
        name: binding.name,
        providerName: providers.find(provider => provider.id === binding.provider)?.name,
        edit: () => open({ provider: binding.provider, bindingName: binding.name, status: "idle" }),
      })) : []}
      footer={!renderInventory && phase === "ready" && tenantKey !== null ? {
        ready: voiceSetupReady(primary, providers),
        flows: () => onNavigate(`/admin/tenants/${encodeURIComponent(tenantKey)}/flows`),
        inventory: () => onNavigate(`/admin/tenants/${encodeURIComponent(tenantKey)}/services`),
      } : undefined}
      breadcrumbs={tenantKey === null
        ? [{ label: "Platform" }, { label: renderInventory ? "Integrations" : "Services" }]
        : [
            { label: "Tenants", href: "/admin", onSelect: () => onNavigate("/admin") },
            { label: tenant.name },
            { label: renderInventory ? "Integrations" : "Setup services" },
          ]}
      back={{ label: tenantKey === null ? "Tenants" : "Platform services",
        select: () => onNavigate(tenantKey === null ? "/admin" : "/admin/platform/services") }}
      headerActions={headerActions}
    >
        {accessDenied ? null : Inventory ? (
          <>
            <InventoryPresentation render={Inventory} directory={directory} revision={retry} removingProvider={removingProvider ?? (loadingNative?.operation === "remove" ? loadingNative.provider : null)}
              onRemove={(provider, name) => { void withNativeSettings({ provider, bindingName: name, operation: "remove" }, settings => requestRemoval(provider, name, settings)); }}
              onManage={(provider, bindingName) => {
                const next = { provider, bindingName, status: "idle" as const };
                if (provider === "telnyx" && (!bindingName || bindingName === "telnyx")) open(next);
                else void withNativeSettings({ provider, bindingName, operation: "manage" }, () => open(next));
              }} />
          </>
        ) : phase === "loading" ? (
          <p role="status">Loading services…</p>
        ) : (
          <TenantSetupPage
            presentation="workspace"
            tenant={tenant}
            connections={primary}
            providers={providers}
            platform={tenantKey === null}
            readOnly={!canEdit}
            platformConnections={platformConnections.filter(
              (binding) => binding.name === binding.provider,
            )}
            unavailable={phase === "unavailable"}
            onRetry={() => setRetry((value) => value + 1)}
            removingProvider={removingProvider}
            onRemoveCredentials={requestRemoval}
            onConnect={(provider) =>
              open({ provider, status: "idle" })
            }
            onBrowse={() =>
              open({ provider: null, status: "idle" })
            }
          />
        )}
    </ScopedServicesView>
  );
}

export function ScopedServicesView({
  inline, dialogOpen, loading, denied, onMain, children, bindings, footer, notice, overlay,
  breadcrumbs, back, headerActions,
}: {
  inline: boolean;
  dialogOpen: boolean;
  loading: boolean;
  denied?: boolean;
  onMain?: (element: HTMLElement | null) => void;
  children: ReactNode;
  bindings: { id: string; providerName?: string; name: string; edit: () => void }[];
  footer?: { ready: boolean; flows: () => void; inventory: () => void };
  notice?: { message: string; kind: "success" | "error"; onDismiss: () => void };
  overlay?: ReactNode;
  breadcrumbs?: BreadcrumbItem[];
  back?: { label: string; select: () => void };
  headerActions?: ReactNode;
}) {
  const Container = inline ? "div" : "main";
  const content = (
    <>
      <Container ref={onMain} className={inline ? undefined : "tenant-setup"} tabIndex={-1}
        inert={dialogOpen || undefined} aria-hidden={dialogOpen || undefined} aria-busy={loading}>
        {denied ? <PageNotice kind="unavailable" title="Access unavailable"
          message="Your role does not allow this action." /> : children}
        {bindings.length > 0 && (
          <section className="setup-service-group" aria-label="Named bindings">
            <h2>Named bindings</h2>
            <div className="flex flex-wrap gap-2">
              {bindings.map(binding => (
                <Button key={binding.id} onClick={binding.edit}>{binding.providerName}: {binding.name}</Button>
              ))}
            </div>
          </section>
        )}
        {footer && (
          <footer className="setup-footer">
            <p role="status">{footer.ready ? "Ready for voice samples"
              : "Connect supported speech and language services to run voice samples."}</p>
            <Button onClick={footer.flows}>View flows</Button>
            <Button variant="ghost" onClick={footer.inventory}>Service inventory</Button>
          </footer>
        )}
      </Container>
      {notice && <PageToast {...notice} />}
      {overlay}
    </>
  );
  if (inline) return content;
  return (
    <AdminShell breadcrumbs={breadcrumbs} headerInert={dialogOpen} headerActions={
      <div className="flex flex-wrap items-center gap-2">
        {back && <Button variant="ghost" onClick={back.select}>{back.label}</Button>}
        {headerActions}
      </div>
    }>{content}</AdminShell>
  );
}
