import { useState } from "react";
import { CheckCircle2, LockKeyhole, Phone, Plus, Search } from "lucide-react";
import { Button } from "../Button";
import { Input } from "../components/ui/input";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "../components/ui/dialog";
import { CustomMcpDialog } from "../integrations/CustomMcpDialog";
import type { Account } from "./SipReview";
import "../mcpStories/mcp-services-story.css";

function AccountPreview({ account, edit, close }: { account: Account; edit: () => void; close: () => void }) {
  const values = [
    ["Connection name", account.name],
    ["Extension", account.extension || "Not specified"],
    ["SIP server", account.server],
    ["TLS port", account.port],
    ["SIP username", account.username],
    ["Password", "••••••••••••"],
    ...(account.auth ? [["Authentication username", account.auth]] : []),
  ];
  return (
    <div className="flex max-h-[90dvh] flex-col">
      <DialogHeader className="shrink-0 border-b p-5 text-left">
        <DialogTitle>Manage SIP account</DialogTitle>
        <DialogDescription>Asterisk · Registered</DialogDescription>
      </DialogHeader>
      <section aria-label="Saved credentials" className="min-h-0 overflow-y-auto p-5">
        <div className="connection-heading">
          <h3>Credentials</h3>
          <Button type="button" variant="ghost" aria-label="Edit credentials" onClick={edit}>
            Edit
          </Button>
        </div>
        <dl className="connection-summary">
          {values.map(([label, value]) => (
            <div key={label} className="min-w-0">
              <dt className="text-muted-foreground">{label}</dt>
              <dd className="wrap-anywhere">
                {label === "Password" ? (
                  <span className="connection-masked-key">
                    <span aria-hidden>{value}</span>
                    <span className="sr-only">Password saved</span>
                  </span>
                ) : (
                  value
                )}
              </dd>
            </div>
          ))}
        </dl>
      </section>
      <DialogFooter className="shrink-0 flex-row justify-end border-t p-4">
        <Button type="button" onClick={close}>
          Done
        </Button>
      </DialogFooter>
    </div>
  );
}

function AccountForm({
  account,
  close,
  save,
}: {
  account?: Account;
  close: () => void;
  save: (account: Account) => void;
}) {
  const [editing, setEditing] = useState(!account);
  const [issue, setIssue] = useState("");
  return (
    <Dialog
      open
      onOpenChange={(visible) => {
        if (!visible) close();
      }}
    >
      <DialogContent className="block overflow-hidden p-0">
        {account && !editing ? (
          <AccountPreview account={account} edit={() => setEditing(true)} close={close} />
        ) : (
          <form
            className="flex max-h-[90dvh] flex-col"
            autoComplete="off"
            onSubmit={(event) => {
              event.preventDefault();
              const fields = new FormData(event.currentTarget);
              const value = (key: string) => String(fields.get(key) ?? "").trim();
              if (!value("name") || !value("server") || !value("username"))
                return setIssue("Enter a name, SIP server and username.");
              save({
                name: value("name"),
                server: value("server"),
                port: value("port"),
                username: value("username"),
                extension: value("extension"),
                auth: value("auth"),
              });
            }}
          >
            <DialogHeader className="shrink-0 border-b p-5 text-left">
              <DialogTitle>{account ? "Edit SIP account" : "Connect SIP"}</DialogTitle>
              <DialogDescription>
                {account
                  ? "Leave the password blank to keep the saved password."
                  : "Connect an existing account on your Asterisk server."}
              </DialogDescription>
            </DialogHeader>
            <div className="min-h-0 space-y-4 overflow-y-auto p-5 text-sm">
              <label className="block font-medium">
                Connection name
                <Input
                  autoFocus={!!account}
                  required
                  className="mt-1.5"
                  name="name"
                  defaultValue={account?.name}
                  placeholder="Library"
                />
              </label>
              <div className="grid grid-cols-[minmax(0,1fr)_5.5rem] gap-3">
                <label className="font-medium">
                  SIP server
                  <Input
                    required
                    className="mt-1.5"
                    name="server"
                    defaultValue={account?.server}
                    placeholder="pbx.example.test"
                  />
                </label>
                <label className="font-medium">
                  TLS port
                  <Input
                    required
                    name="port"
                    type="number"
                    min={1}
                    max={65535}
                    className="mt-1.5"
                    defaultValue={account?.port ?? "5061"}
                  />
                </label>
              </div>
              <label className="block font-medium">
                SIP username
                <Input
                  required
                  className="mt-1.5"
                  name="username"
                  defaultValue={account?.username}
                  placeholder="library-desk"
                />
              </label>
              <label className="block font-medium">
                Password
                <Input
                  required={!account}
                  className="mt-1.5"
                  type="password"
                  autoComplete="new-password"
                  placeholder={account ? "Leave blank to keep current password" : "SIP password"}
                />
              </label>
              <label className="block font-medium">
                Extension <span className="font-normal text-muted-foreground">(optional)</span>
                <Input
                  className="mt-1.5"
                  name="extension"
                  inputMode="numeric"
                  pattern="[0-9]+"
                  defaultValue={account?.extension}
                  placeholder="2001"
                />
              </label>
              <p className="text-xs text-muted-foreground">
                What callers dial to reach this account. Your PBX controls routing.
              </p>
              <details open={!!account?.auth}>
                <summary className="cursor-pointer">Use a different authentication username</summary>
                <label className="mt-3 block">
                  Authentication username
                  <Input className="mt-1" name="auth" defaultValue={account?.auth} />
                </label>
              </details>
              <p className="flex items-start gap-2 rounded-md bg-muted p-3 text-xs leading-5 text-muted-foreground">
                <LockKeyhole className="mt-0.5 size-4 shrink-0" />
                Preview only. Use sample values. Registration is simulated and passwords are discarded.
              </p>
              {issue && <p role="alert">{issue}</p>}
            </div>
            <DialogFooter className="shrink-0 flex-row justify-end border-t p-4">
              <Button
                type="button"
                onClick={() => {
                  if (!account) return close();
                  setIssue("");
                  setEditing(false);
                }}
              >
                Cancel
              </Button>
              <Button type="submit" variant="primary">
                {account ? "Save changes" : "Connect SIP"}
              </Button>
            </DialogFooter>
          </form>
        )}
      </DialogContent>
    </Dialog>
  );
}

export function SipAccounts({
  accounts,
  open,
  onSave,
}: {
  accounts: Account[];
  open: boolean;
  onSave: (rows: Account[]) => void;
}) {
  const [editing, setEditing] = useState<number | null>(open ? -1 : null);
  const [search, setSearch] = useState("");
  const [mcp, setMcp] = useState(false);
  const [category, setCategory] = useState("Telephony");
  const [added, setAdded] = useState("");
  const rows = accounts
    .map((item, index) => ({ ...item, index }))
    .filter((row) =>
      [row.name, row.extension, row.username, row.server, "Asterisk SIP"]
        .join(" ")
        .toLowerCase()
        .includes(search.trim().toLowerCase()),
    );
  return (
    <main className="mcp-services-preview mx-auto w-full max-w-[1600px] px-4 pb-8 sm:px-6">
      <nav className="mb-6 text-sm text-muted-foreground">
        Integrations / <span className="text-foreground">{category}</span>
      </nav>
      <div className="mcp-page-heading service-directory-heading">
        <h1>Integrations</h1>
        <div className="mcp-search">
          <Search size={16} />
          <input
            aria-label="Search integrations"
            placeholder="Search all integrations…"
            value={search}
            onChange={(event) => setSearch(event.target.value)}
          />
        </div>
        <div className="flex flex-wrap gap-2">
          <Button variant="primary" onClick={() => setEditing(-1)}>
            <Plus size={16} />
            Connect SIP
          </Button>
          <Button variant="primary" onClick={() => setMcp(true)}>
            <Plus size={16} />
            Connect MCP
          </Button>
        </div>
      </div>
      <div className="service-directory-layout">
        <aside className="service-directory-sidebar">
          <nav className="service-directory-categories">
            {["Connected", "Telephony"].map((label) => (
              <a
                key={label}
                href={"#" + label}
                aria-current={category === label ? "page" : undefined}
                onClick={(e) => {
                  e.preventDefault();
                  setCategory(label);
                }}
              >
                {label}
                <span>{accounts.length}</span>
              </a>
            ))}
          </nav>
        </aside>
        <section className="service-directory-group min-w-0">
          <h2>SIP accounts</h2>
          {added && (
            <p role="status" className="mb-3 text-sm text-muted-foreground">
              {added} saved for this preview.
            </p>
          )}
          <div className="service-directory-list">
            {rows.map((row) => (
              <article key={row.index} className="flex flex-wrap items-start gap-3 border-b py-5">
                <div className="rounded-lg border bg-muted p-2.5">
                  <Phone size={19} />
                </div>
                <div className="min-w-0 flex-1 space-y-1">
                  <h3>{row.name}</h3>
                  <p className="text-sm text-muted-foreground">
                    Asterisk{row.extension && " · Ext. " + row.extension}
                    <span className="hidden sm:inline"> · </span>
                    <span className="block wrap-anywhere sm:inline">
                      {row.username}@{row.server}
                    </span>
                  </p>
                </div>
                <div className="flex w-full items-center justify-between gap-4 sm:w-auto">
                  <span className="flex items-center gap-1.5 text-xs text-[var(--admin-green)]">
                    <CheckCircle2 size={15} />
                    Registered
                  </span>
                  <Button onClick={() => setEditing(row.index)}>Manage</Button>
                </div>
              </article>
            ))}
            {!rows.length && <p className="py-5 text-muted-foreground">No matching SIP accounts.</p>}
          </div>
        </section>
      </div>
      {editing !== null && (
        <AccountForm
          account={accounts[editing]}
          close={() => setEditing(null)}
          save={(value) => {
            onSave(editing < 0 ? [value, ...accounts] : accounts.map((item, i) => (i === editing ? value : item)));
            setSearch("");
            setEditing(null);
            setAdded(value.name);
          }}
        />
      )}
      {mcp && (
        <CustomMcpDialog
          tenantKey="library"
          csrfToken="preview"
          fetchImpl={async () => Response.json({}, { status: 503 })}
          onSessionExpired={() => {}}
          onClose={() => setMcp(false)}
          onConnected={() => setMcp(false)}
          onAuthorize={() => setMcp(false)}
        />
      )}
    </main>
  );
}
