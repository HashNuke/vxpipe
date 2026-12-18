import { Phone, Trash2 } from "lucide-react";
import { Button } from "../Button";

type Row = {
  id: string;
  name: string;
  extension: string;
  username: string;
  status?: string;
  manage?: () => void;
  remove?: () => void;
};

export function SipAccountRows({ accounts, error, refresh }: {
  accounts: Row[];
  error?: string;
  refresh: () => void;
}) {
  return (
    <section className="service-directory-group" aria-label="SIP accounts">
      <h2>SIP accounts</h2>
      {error && <p role="alert">{error} <Button onClick={refresh}>Refresh</Button></p>}
      {accounts.map(account => (
        <article key={account.id} className="service-directory-row">
          <Phone size={20} aria-hidden />
          <div className="service-directory-name">
            <h3>{account.name}</h3>
            <span>Asterisk · {account.extension ? "Ext. " + account.extension : account.username}</span>
          </div>
          <div className="directory-row-actions">
            <span className="capitalize">{account.status}</span>
            {account.manage && (
              <>
                <Button aria-label={"Manage " + account.name} onClick={account.manage}>Manage</Button>
                <Button variant="ghost" aria-label={"Remove " + account.name}
                  disabled={!account.remove} title={account.remove ? "Remove SIP account" : "Used by a flow"}
                  onClick={account.remove}>
                  <Trash2 size={16} />
                </Button>
              </>
            )}
          </div>
        </article>
      ))}
    </section>
  );
}
