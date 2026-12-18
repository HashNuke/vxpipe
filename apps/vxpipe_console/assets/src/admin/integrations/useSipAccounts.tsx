import { EditorTheme } from "../flowEditor/EditorTheme";
import { useEffect, useState } from "react";
import { Phone, Plus, Trash2 } from "lucide-react";
import { Button } from "../Button";
import { AccountForm, type Account } from "./SipAccountDialog";
import type { IntegrationFetch } from "./useInventory";

type Saved = Account & { id: string; version: number; service: string; flows: number };
const errors: Record<string, string> = {
  sip_account_unavailable: "This account is unavailable. Check your account details.",
  sip_account_conflict: "The account changed or already exists. Refresh and retry.",
  sip_account_in_use: "Remove this account from drafts and published flows first.",
  sip_server_not_allowed: "This SIP server and port have not been approved by your administrator.",
  invalid_sip_account: "Check your account details. Changing servers requires a new password.",
};

export function useSipAccounts(
  tenant: string | null,
  request: IntegrationFetch,
  csrf: string,
  write: boolean,
  category: string,
  search: string,
  expired: () => void,
) {
  const [inventory, setInventory] = useState<{ tenant: string; accounts: Saved[]; error?: string }>();
  const [dialog, setDialog] = useState<{ tenant: string; account?: Saved }>();
  const [revision, setRevision] = useState(0);
  const base = "/api/tenants/" + encodeURIComponent(tenant ?? "") + "/sip-accounts";
  const visible = ["connected", "telephony", "search"].includes(category);
  const canEdit = !!tenant && !!csrf && write;
  useEffect(() => {
    if (!tenant || !visible) return;
    const controller = new AbortController();
    const { signal } = controller;
    let timer: number | undefined;
    async function load(key: string) {
      try {
        const response = await request(base, { signal, credentials: "same-origin", cache: "no-store" });
        if (signal.aborted) return;
        if (response.status === 401) return expired();
        if (!response.ok) throw new Error();
        const body = await response.json();
        if (signal.aborted || !Array.isArray(body.accounts)) return;
        const accounts = body.accounts.map((row: Saved) => ({
          ...row,
          port: String(row.port),
          extension: row.extension ?? "",
          auth: row.auth ?? "",
        }));
        setInventory({ tenant: key, accounts });
        if (accounts.length) timer = window.setTimeout(() => load(key), 15000);
      } catch {
        if (!signal.aborted) setInventory({ tenant: key, accounts: [], error: "SIP accounts unavailable." });
      }
    }
    void load(tenant);
    return () => {
      controller.abort();
      window.clearTimeout(timer);
    };
  }, [tenant, visible, base, request, expired, revision]);

  async function change(method: string, current?: Saved, fields?: Account, password?: string) {
    const response = await request(base + (current ? "/" + encodeURIComponent(current.id) : ""), {
      method,
      credentials: "same-origin",
      headers: { "content-type": "application/json", "x-csrf-token": csrf },
      body: JSON.stringify({
        ...fields,
        ...(fields && {
          port: Number(fields.port),
          auth: fields.auth || null,
          extension: fields.extension || null,
        }),
        ...(current && { version: current.version }),
        ...(password && { password }),
      }),
    }).catch(() => undefined);
    if (response?.status === 401) expired();
    if (!response?.ok) {
      const body = await response?.json().catch(() => null);
      throw new Error(errors[body?.error?.code] ?? "Could not update SIP accounts.");
    }
    setDialog(undefined);
    setRevision((n) => n + 1);
  }

  const current = inventory?.tenant === tenant ? inventory : undefined;
  const matches = current?.accounts.filter((a) =>
    [a.name, a.extension, a.username, a.server, "Asterisk SIP"]
      .join(" ")
      .toLowerCase()
      .includes(search.trim().toLowerCase()),
  );
  return {
    action: canEdit && (
      <Button
        variant="primary"
        className="service-directory-custom-action"
        onClick={() => setDialog({ tenant })}
      >
        <Plus size={16} aria-hidden />
        Connect SIP
      </Button>
    ),
    dialog: canEdit && dialog?.tenant === tenant && (
      <EditorTheme>
        <AccountForm
          key={tenant + dialog.account?.id}
          account={dialog.account}
          close={() => setDialog(undefined)}
          save={(fields, password) =>
            change(dialog.account ? "PUT" : "POST", dialog.account, fields, password)
          }
        />
      </EditorTheme>
    ),
    rows:
      visible && (current?.error || matches?.length) ? (
        <section className="service-directory-group" aria-label="SIP accounts">
          <h2>SIP accounts</h2>
          {current?.error && (
            <p role="alert">
              {current.error} <Button onClick={() => setRevision((n) => n + 1)}>Refresh</Button>
            </p>
          )}
          {matches?.map((a) => (
            <article key={a.id} className="service-directory-row">
              <Phone size={20} aria-hidden />
              <div className="service-directory-name">
                <h3>{a.name}</h3>
                <span>Asterisk · {a.extension ? "Ext. " + a.extension : a.username}</span>
              </div>
              <div className="directory-row-actions">
                <span className="capitalize">{a.status}</span>
                {canEdit && (
                  <>
                    <Button aria-label={"Manage " + a.name} onClick={() => setDialog({ tenant, account: a })}>
                      Manage
                    </Button>
                    <Button
                      variant="ghost"
                      aria-label={"Remove " + a.name}
                      disabled={a.flows > 0}
                      title={a.flows ? "Used by a flow" : "Remove SIP account"}
                      onClick={() => {
                        if (window.confirm("Remove " + a.name + " from this tenant?"))
                          void change("DELETE", a).catch((error) =>
                            setInventory({ tenant, accounts: current!.accounts, error: error.message }),
                          );
                      }}
                    >
                      <Trash2 size={16} />
                    </Button>
                  </>
                )}
              </div>
            </article>
          ))}
        </section>
      ) : null,
  };
}
