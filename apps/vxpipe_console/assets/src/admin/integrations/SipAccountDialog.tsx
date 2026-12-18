import { useState } from "react";
import { LockKeyhole } from "lucide-react";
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

export type Account = {
  name: string;
  server: string;
  port: string;
  username: string;
  extension: string;
  auth?: string;
  status?: string;
};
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
        <DialogDescription>Asterisk · {account.status ?? "Registered"}</DialogDescription>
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

export function AccountForm({
  account,
  close,
  save,
  preview = false,
}: {
  account?: Account;
  close: () => void;
  preview?: boolean;
  save: (account: Account, password: string) => Promise<void> | void;
}) {
  const [editing, setEditing] = useState(!account);
  const [busy, setBusy] = useState(false);
  const [issue, setIssue] = useState("");
  return (
    <Dialog
      open
      onOpenChange={(visible) => {
        if (!visible && !busy) close();
      }}
    >
      <DialogContent className="block overflow-hidden p-0">
        {account && !editing ? (
          <AccountPreview account={account} edit={() => setEditing(true)} close={close} />
        ) : (
          <form
            className="flex max-h-[90dvh] flex-col"
            autoComplete="off"
            onSubmit={async (event) => {
              event.preventDefault();
              const fields = new FormData(event.currentTarget);
              const value = (key: string) => String(fields.get(key) ?? "").trim();
              if (!value("name") || !value("server") || !value("username"))
                return setIssue("Enter a name, SIP server and username.");
              if (busy) return;
              setBusy(true);
              try {
                await save(
                  {
                    name: value("name"),
                    server: value("server"),
                    port: value("port"),
                    username: value("username"),
                    extension: value("extension"),
                    auth: value("auth"),
                  },
                  String(fields.get("password") ?? ""),
                );
              } catch (error) {
                setIssue(error instanceof Error ? error.message : "Could not save SIP account.");
              } finally {
                setBusy(false);
              }
            }}
          >
            <DialogHeader className="shrink-0 border-b p-5 text-left">
              <DialogTitle>{account ? "Edit SIP account" : "Connect SIP"}</DialogTitle>
              <DialogDescription>
                {account
                  ? "Leave the password blank to keep the saved password. Changing the server, port or authentication identity requires a new password. Disconnect flows before changing these fields."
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
                  name="password"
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
                {preview
                  ? "Preview only. Use sample values. Registration is simulated and passwords are discarded."
                  : "Use a server approved by your administrator. Calls use TLS and encrypted audio."}
              </p>
            </div>
            {issue && <p role="alert" className="shrink-0 border-t px-5 py-3 text-sm text-destructive">{issue}</p>}
            <DialogFooter className="shrink-0 flex-row justify-end border-t p-4">
              <Button
                type="button"
                disabled={busy}
                onClick={() => {
                  if (!account) return close();
                  setIssue("");
                  setEditing(false);
                }}
              >
                Cancel
              </Button>
              <Button disabled={busy} type="submit" variant="primary">
                {account ? "Save changes" : "Connect SIP"}
              </Button>
            </DialogFooter>
          </form>
        )}
      </DialogContent>
    </Dialog>
  );
}
