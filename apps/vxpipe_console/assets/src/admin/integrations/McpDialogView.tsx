import { ConnectionIcon } from "../ConnectionIcon";
import { useState, type ReactNode } from "react";
import { RefreshCw } from "lucide-react";
import { Button } from "../Button";
import { ConnectionHeader } from "../ConnectionDetails";
import { SetupDialog } from "../SetupDialog";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "../components/ui/tabs";
import type { SetupServiceScope } from "../setupCatalog";
import "../connection.css";
import "../integrations/mcp-services.css";

type Management = {
  status: "loading" | "ready" | "failed";
  editing: boolean;
  tools: string[];
  retry: () => void;
  refresh?: () => void;
  override?: () => void;
  disconnect?: () => void;
};

export function McpDialogView({ title, scope, inherited, busy, onClose, management, form, error }: {
  title: string;
  scope: SetupServiceScope;
  inherited: boolean;
  busy: boolean;
  onClose: () => void;
  management?: Management;
  form: ReactNode;
  error?: string;
}) {
  const [tab, setTab] = useState("authentication");
  const [search, setSearch] = useState("");
  return <div className="mcp-services-preview"><SetupDialog title={title} onClose={onClose} busy={busy} anchorTop={!!management}
    headerContent={<ConnectionHeader name={title} logo={<ConnectionIcon size={32} />}
      scope={scope}
      tags={inherited ? ["Inherited from platform"] : []} />}>
    {management ? <>
      <Tabs className="mcp-manage-tabs" value={tab} onValueChange={setTab}>
        <TabsList className="mcp-manage-tab-list" variant="line" aria-label="Connection settings"><TabsTrigger value="authentication">Authentication</TabsTrigger><TabsTrigger value="tools">Tools</TabsTrigger></TabsList>
        <TabsContent value="authentication" className="mcp-manage-auth">{form}</TabsContent>
        <TabsContent value="tools" className="mcp-tools-panel">
          <div className="mcp-tools-heading"><h3>Available tools ({management.tools.length})</h3>{management.refresh && <Button aria-label="Refresh tools" disabled={busy} onClick={management.refresh}><RefreshCw size={16} aria-hidden className={busy ? "mcp-spinner" : undefined} />Refresh tools</Button>}</div>
          <div className="mcp-search"><input type="search" aria-label="Search tools" placeholder="Search tools…" value={search} onChange={event => setSearch(event.target.value)} /></div>
          {management.status === "loading" ? <p role="status">Loading tools…</p> : management.status === "failed" ? <p role="alert">Could not load tools. <Button onClick={management.retry}>Retry tools</Button></p> : <ul className="mcp-tool-list" aria-label="Available tools">{management.tools.filter(tool => tool.toLowerCase().includes(search.toLowerCase())).map(tool => <li key={tool}><code>{tool}</code></li>)}{management.tools.length === 0 && <li>No tools available.</li>}</ul>}
          {error && <p role="alert" className="mcp-error">{error}</p>}
        </TabsContent>
      </Tabs>
      {(!management.editing || tab === "tools") && <footer className="mcp-dialog-footer mcp-manage-footer">{management.override && <Button className="mcp-primary" disabled={busy} onClick={management.override}>Connect tenant account</Button>}{management.disconnect && <Button className="mcp-disconnect" variant="ghost" disabled={busy} onClick={management.disconnect}>Disconnect</Button>}<Button disabled={busy} onClick={onClose}>Close</Button></footer>}
    </> : form}
  </SetupDialog></div>;
}
