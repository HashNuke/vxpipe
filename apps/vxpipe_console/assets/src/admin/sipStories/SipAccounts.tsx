import { useState } from "react";
import { CheckCircle2, Phone, Plus, Search } from "lucide-react";
import { Button } from "../Button";
import { AccountForm } from "../integrations/SipAccountDialog";
import { CustomMcpDialog } from "../integrations/CustomMcpDialog";
import type { Account } from "./SipReview";
import "../mcpStories/mcp-services-story.css";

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
        <AccountForm preview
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
