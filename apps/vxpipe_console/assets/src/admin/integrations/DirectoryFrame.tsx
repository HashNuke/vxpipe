import { localCategories } from "./directoryCategories";
import { Link } from "react-router";
import { Fragment, type ReactNode } from "react";
import { Building2, ChevronRight, Plus, RefreshCw, Search } from "lucide-react";
import { Button } from "../Button";
import { shouldInterceptNavigation } from "../shouldInterceptNavigation";
import "../integrations/mcp-services.css";


export function DirectoryFrame({
  tenant, title, label, base, category, categoriesList, loadingCategories, categoriesFailed,
  refreshCategories, selectCategory, searchInput, onSearch, retryDirectory, busy,
  connectSip, connectMcp, children,
}: {
  tenant?: { key: string; name: string } | null;
  title: string;
  label: string;
  base: string;
  category: string;
  categoriesList: typeof localCategories;
  loadingCategories: boolean;
  categoriesFailed: boolean;
  refreshCategories?: () => void;
  selectCategory: (id: string) => void;
  searchInput: string;
  onSearch: (value: string) => void;
  retryDirectory?: () => void;
  busy: boolean;
  connectSip?: () => void;
  connectMcp?: () => void;
  children: ReactNode;
}) {
  return <>
    {base === "/platform/services" && <nav aria-label="Integration breadcrumb" className="mb-6 text-sm text-[var(--admin-muted)]">Integrations <span aria-hidden="true"> / </span><span className="text-[var(--admin-ink)]">{label}</span></nav>}
    {tenant && <nav aria-label="Breadcrumb" className="mb-6 flex min-w-0 items-center gap-2 text-[13px] text-[var(--admin-muted)]">
      <Building2 size={15} className="shrink-0" aria-hidden />
      <Link className="truncate hover:underline" to={`/t/${encodeURIComponent(tenant.key)}/dashboard`}>{tenant.name}</Link>
      <ChevronRight size={14} className="shrink-0" aria-hidden />
      <span aria-current="page" className="text-[var(--admin-ink)]">Integrations</span>
    </nav>}
    <div className="mcp-page-heading service-directory-heading">
      <h1>{title}</h1>
      <div className="mcp-search"><Search size={17} aria-hidden /><input aria-label="Search integrations" type="search" placeholder="Search all integrations…" maxLength={200} value={searchInput} onChange={event => onSearch(event.target.value)} /></div>
      <div className="flex flex-wrap gap-2">{connectSip && (
        <Button variant="primary" className="service-directory-custom-action" onClick={connectSip}>
          <Plus size={16} aria-hidden />
          Connect SIP
        </Button>
      )}
      {connectMcp && <Button variant="primary" className="service-directory-custom-action" onClick={connectMcp}><Plus size={16} aria-hidden />Connect MCP</Button>}</div>
    </div>
    <div className="service-directory-layout">
      <aside className="service-directory-sidebar" aria-label="Integration categories and status">
        <nav className="service-directory-categories integration-navigation" aria-label="Integration categories">{(loadingCategories ? localCategories : categoriesList).map((item, index) => <Fragment key={item.id}>
          {index === 1 && <div className="directory-category-heading">
            <h2>Categories</h2>
            {refreshCategories && <Button variant="ghost" aria-label="Refresh categories" title="Refresh categories"
              disabled={loadingCategories} onClick={refreshCategories}><RefreshCw size={15} aria-hidden /></Button>}
          </div>}
          {index === 3 && <hr className="service-directory-category-separator" />}
          <a href={`${base}/${item.id}`} aria-current={category === item.id ? "page" : undefined} onClick={event => { if (shouldInterceptNavigation(event)) { event.preventDefault(); selectCategory(item.id); } }}><span>{item.name}</span>{"count" in item && <span>{item.count}</span>}</a>
        </Fragment>)}
          {loadingCategories && <div className="directory-category-skeleton animate-pulse motion-reduce:animate-none" role="status" aria-label="Loading categories">
            {[0, 1, 2].map(row => <div className="directory-skeleton-shape" key={row} />)}
          </div>}
        </nav>
        <div className="service-directory-mobile-category"><select aria-label="Category" value={category} onChange={event => selectCategory(event.target.value)}>
          {categoriesList.map(item => <option key={item.id} value={item.id}>{item.name}</option>)}
          {!categoriesList.some(item => item.id === category) && <option value={category}>{label}</option>}
        </select></div>
        {refreshCategories && categoriesFailed && <p role="alert" className="text-sm">Couldn’t load categories. Use Refresh categories to try again.</p>}
        {retryDirectory && <div className="directory-sidebar-notice" role="alert"><div><strong>Integration directory unavailable</strong><Button variant="ghost" aria-label="Retry directory" onClick={retryDirectory}><RefreshCw size={15} aria-hidden /></Button></div><p>Built-in and connected integrations remain available.</p></div>}
      </aside>
      <div className="service-directory-results" aria-busy={busy}>
        {children}
      </div>
    </div>
  </>;
}
