---
version: alpha
name: Vxpipe Operator's Bench
description: A compact operational console for voice-agent orchestration.
colors:
  engine-ink: "oklch(0.141 0.005 285.823)"
  bench-charcoal: "oklch(0.21 0.006 285.885)"
  worktop-gray: "oklch(0.274 0.006 286.033)"
  muted-readout: "oklch(0.48 0.014 285.938)"
  subtle-divider: "oklch(0.705 0.015 286.067)"
  divider-gray: "oklch(0.92 0.004 286.32)"
  panel-gray: "oklch(0.967 0.001 286.375)"
  console-paper: "oklch(0.985 0 0)"
  clean-canvas: "oklch(1 0 0)"
  signal-green: "oklch(0.51 0.13 162.48)"
  signal-green-soft: "oklch(0.95 0.055 162.48)"
  fault-coral: "oklch(0.56 0.185 22.23)"
  fault-coral-soft: "oklch(0.96 0.045 22.23)"
  agent-violet: "oklch(0.585 0.233 277.117)"
  client-blue: "oklch(0.55 0.19 259.815)"
  selection-blue-soft: "oklch(0.96 0.025 259.815)"
  focus-blue: "oklch(0.623 0.214 259.815 / 0.28)"
typography:
  title:
    fontFamily: "Inter, ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, Segoe UI, sans-serif"
    fontSize: "16px"
    fontWeight: 700
    lineHeight: 1.5
  navigation-title:
    fontFamily: "Inter, ui-sans-serif, system-ui, sans-serif"
    fontSize: "24px"
    fontWeight: 650
    lineHeight: 1.3
    letterSpacing: "-0.025em"
  navigation-control:
    fontFamily: "Inter, ui-sans-serif, system-ui, sans-serif"
    fontSize: "13px"
  detail-title:
    fontFamily: "Geist Mono, SFMono-Regular, Consolas, Liberation Mono, monospace"
    fontSize: "20px"
    fontWeight: 700
    lineHeight: 1.2
    letterSpacing: "-0.02em"
  body:
    fontFamily: "Inter, ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, Segoe UI, sans-serif"
    fontSize: "16px"
    fontWeight: 400
    lineHeight: 1.5
  control:
    fontFamily: "Inter, ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, Segoe UI, sans-serif"
    fontSize: "14px"
    fontWeight: 500
    lineHeight: 1.4286
  bench-label:
    fontFamily: "Geist Mono, SFMono-Regular, Consolas, Liberation Mono, monospace"
    fontSize: "12px"
    fontWeight: 700
    lineHeight: 1.3333
    letterSpacing: "0.05em"
  telemetry:
    fontFamily: "Geist Mono, SFMono-Regular, Consolas, Liberation Mono, monospace"
    fontSize: "12px"
    fontWeight: 400
    lineHeight: 1.5
rounded:
  none: "0px"
  sm: "4px"
  md: "6px"
  lg: "8px"
spacing:
  micro: "4px"
  xs: "8px"
  sm: "12px"
  md: "16px"
  lg: "24px"
  xl: "32px"
components:
  button-active:
    backgroundColor: "{colors.signal-green}"
    textColor: "oklch(0.9793 0.0207 166.11)"
    typography: "{typography.control}"
    rounded: "{rounded.md}"
    padding: "8px 18px"
    height: "36px"
  button-primary-light:
    backgroundColor: "{colors.bench-charcoal}"
    textColor: "{colors.console-paper}"
    typography: "{typography.control}"
    rounded: "{rounded.md}"
    height: "36px"
  button-primary-dark:
    backgroundColor: "{colors.divider-gray}"
    textColor: "{colors.bench-charcoal}"
    typography: "{typography.control}"
    rounded: "{rounded.md}"
    height: "36px"
  panel-light:
    backgroundColor: "{colors.clean-canvas}"
    textColor: "{colors.muted-readout}"
    rounded: "{rounded.sm}"
  panel-dark:
    backgroundColor: "{colors.bench-charcoal}"
    textColor: "{colors.console-paper}"
    rounded: "{rounded.sm}"
  segmented-tab:
    typography: "{typography.bench-label}"
    rounded: "{rounded.sm}"
    padding: "4px 8px"
    height: "33px"
  navigation-link:
    typography: "{typography.navigation-control}"
    rounded: "{rounded.sm}"
    padding: "8px 12px"
  tenant-picker:
    typography: "{typography.navigation-control}"
    rounded: "{rounded.md}"
    padding: "9px 12px"
  input:
    typography: "{typography.control}"
    rounded: "{rounded.md}"
    padding: "8px 12px"
    height: "36px"
---

# Design System: Vxpipe Operator's Bench

## Overview

**Creative North Star: "The Operator's Bench"**

The Operator's Bench treats each screen as a working instrument: technical,
calm, and dependable. The interface is compact and information-dense without
feeling hurried; hierarchy comes from alignment, mono labels, borders, and
restrained semantic color rather than decorative emphasis.

Surfaces stay quiet so state is unmistakable. Neutral panels form a stable
frame; Signal Green marks readiness and action, Fault Coral marks unavailable or
error states, and identity hues remain tied to agent and client roles. Controls
feel instrument-like and state-explicit.

**Key Characteristics:**

- Compact operational density
- Dual light and dark neutral work surfaces
- Sans-serif actions paired with uppercase mono labels and readouts
- Saturated color reserved for state and identity
- Flat, bordered panels with shallow corners

## Colors

The palette is a neutral instrument housing with bright, narrowly assigned
signals. Light and dark themes remap the same semantic hierarchy rather than
introducing separate personalities.

### Primary

- **Engine Ink** (`oklch(0.141 0.005 285.823)`): The darkest canvas and the
  strongest light-theme text.
- **Console Paper** (`oklch(0.985 0 0)`): Primary dark-theme text and the soft
  white used against dense controls.

### Secondary

- **Signal Green** (`oklch(0.51 0.13 162.48)`): Connection, readiness, live
  sources, and the principal affirmative action.
- **Signal Green Soft** (`oklch(0.95 0.055 162.48)`): A quiet halo or backing
  surface for positive status; it never replaces the stronger state marker.
- **Fault Coral** (`oklch(0.56 0.185 22.23)`): Unavailable, disconnected,
  destructive, failed, or incomplete operational state.
- **Fault Coral Soft** (`oklch(0.96 0.045 22.23)`): Background for bounded
  warnings and failure notices paired with explicit text.

### Tertiary

- **Agent Violet** (`oklch(0.585 0.233 277.117)`): Agent identity and
  agent-originated information.
- **Client Blue** (`oklch(0.55 0.19 259.815)`): Client identity and
  client-originated information.
- **Selection Blue Soft** (`oklch(0.96 0.025 259.815)`): Selected rows and
  evidence items without competing with semantic state color.
- **Focus Blue** (`oklch(0.623 0.214 259.815 / 0.28)`): Visible focus outline
  for keyboard interaction.

### Neutral

- **Clean Canvas** (`oklch(1 0 0)`): Light-theme page and panel surfaces.
- **Panel Gray** (`oklch(0.967 0.001 286.375)`): Light-theme grouped controls
  and muted regions.
- **Divider Gray** (`oklch(0.92 0.004 286.32)`): Light-theme panel borders and
  input strokes.
- **Subtle Divider** (`oklch(0.705 0.015 286.067)`): Secondary icons and quiet
  structural cues.
- **Muted Readout** (`oklch(0.48 0.014 285.938)`): Secondary copy and dormant
  values.
- **Bench Charcoal** (`oklch(0.21 0.006 285.885)`): Dark-theme panel surface.
- **Worktop Gray** (`oklch(0.274 0.006 286.033)`): Dark-theme grouped controls
  and raised tonal regions.

### Named Rules

**The State Owns Color Rule.** Saturated hues are reserved for operational state
and participant identity; neutral structure carries everything else.

**The Theme Is a Remap Rule.** Light and dark modes preserve hierarchy and
semantic assignments rather than merely inverting pixels.

**The Quiet Canvas Rule.** Do not add decorative gradients or brand color washes
to operational surfaces.

## Typography

**Title and Body Font:** Inter with the system sans-serif stack

Console and Storybook share `apps/vxpipe_console/assets/src/fonts.css` for locally
served Inter and Geist Mono fonts. Console owns the Fontsource dependencies; the
asset build emits the font files alongside its CSS. `src/typography.css` defines
`--font-sans` for both regular Console text and shadcn/Tailwind `font-sans` controls.
Keep this font choice consistent across production and previews; a font's popularity
is not a reason to change the product typography.

**Label/Mono Font:** Geist Mono with SFMono-Regular, Consolas, Liberation Mono, and
monospace fallbacks

**Character:** The sans-serif face keeps instructions and controls calm and
immediate. Monospaced labels and telemetry give the workbench its technical
cadence without turning all content into terminal cosplay.

### Hierarchy

- **Title** (700, 16px, 1.5): Compact workspace and product titles.
- **Navigation Title**: Sans-serif page headings in the shared administration
  shell; reduce to 22px at the 760px phone breakpoint.
- **Navigation Control**: Sidebar links, tenant search and supporting copy.
  Group labels are 12px semibold sentence case rather than workbench mono tabs.
- **Detail Title** (700, 20px, 1.2, -0.02em): The selected operational object
  inside a workbench.
- **Body** (400, 16px, 1.5): Empty states, instructions, and general interface
  copy.
- **Control** (500, 14px, 1.4286): Buttons, selectors, and compact actions.
- **Bench Label** (700, 12px, 1.3333, 0.05em): Uppercase panel headings, tabs,
  and short operational categories.
- **Telemetry** (400, 12px, 1.5): Timestamps, identifiers, transport values, and
  event-stream data.

### Named Rules

**The Readout Split Rule.** Use sans-serif type for prose and actions; use mono
for terse labels, identifiers, status values, and timestamps.

## Layout

The console uses a 4px base unit with working intervals at 8px, 12px, 16px,
24px, and 32px. Desktop gutters are intentionally tight: panels commonly sit
inside 8px padding with 8px to 16px gaps. Space communicates grouping, not
luxury.

At 640px and above, the interface becomes a resizable workspace: media,
conversation, and information panels divide the main row, while the event stream
occupies a vertically resizable region below. Below 640px, one full-height panel
is active at a time and a fixed 48px bottom tab bar switches among media,
conversation, information, and events. The mobile header compresses to the logo
and essential controls, and horizontal scrolling is not permitted.

Ordinary administration pages use a 232px sticky, viewport-height navigation
rail and a flexible workspace bounded at 1600px. Content padding is 36px by 32px;
at 760px and below it becomes 24px by 16px and a compact Menu bar replaces the
rail. The modal drawer is at most 300px or 88vw wide. The rail scrolls independently
when its content exceeds the viewport. Diagnostics uses the same navigation in
an independent island with a fixed desktop rail; its external content receives
the matching 232px offset, removed on phones. The island host has no viewport
minimum height, so it does not push the external content below the fold.

Other data-dense operator pages use a bounded shell up to 1600px with 12px to 16px
gutters. Their multi-column work areas reflow by 760px: low-priority summary
columns may disappear, dense rows may become two-column records, and adjacent
evidence regions stack. Long identifiers truncate inside their own cells and raw
payloads scroll locally; the page itself must not widen beyond the viewport.

**The One Working Surface Rule.** Group related tools inside one bordered panel;
do not create decorative cards inside cards.

**The Container Owns Overflow Rule.** Wide matrices and raw readouts contain
their own overflow; responsive pages never create page-level horizontal scroll.

## Elevation & Depth

Depth is flat and structural. Core panels and controls use tonal layering and
one-pixel borders at rest, with no shadow. Short ambient shadows are reserved for
temporary overlays such as menus, popovers, and tooltips; opening an overlay is
the reason elevation appears.

**The Flat at Rest Rule.** Core work surfaces never float; one-pixel dividers and
tonal contrast define hierarchy. Shadows belong only to temporary overlays.

## Shapes

The form language is shallow and engineered. Panels and segmented controls use
gently clipped 4px corners; standard buttons and inputs use 6px corners; larger
8px corners are exceptional. Square and rectangular silhouettes dominate, with
full circles reserved for inherently circular controls or indicators.

**The Tool, Not Toy Rule.** Keep corners shallow and functional; do not turn
ordinary content, labels, or panels into pills.

## Components

Components are compact, instrument-like, and state-explicit. Each state change
must be legible through more than decoration alone.

### Buttons

- **Shape:** Shallow rounded rectangle (6px) at a standard 36px height.
- **Active / Connect:** Signal Green with pale signal text, 14px medium-weight
  sans type, and 8px by 18px padding.
- **Primary:** Engine Ink on light surfaces and Divider Gray on dark surfaces.
- **Ghost:** Transparent at rest, then a quiet neutral tonal fill on hover.
- **Focus:** A visible 3px semantic ring; hover and state transitions use the
  standard 150ms easing.

### Panels / Containers

- **Corner Style:** Shallow 4px corners.
- **Background:** Clean Canvas in light mode and Bench Charcoal in dark mode.
- **Shadow Strategy:** None at rest.
- **Border:** One-pixel neutral divider, including between panel headers and
  content.
- **Internal Padding:** Usually 8px, increasing to 12px or 16px when the panel
  width permits.

### Inputs / Fields

- **Style:** 36px high, 6px corners, neutral stroke or tonal fill, and compact
  14px text.
- **Focus:** A visible 3px neutral ring and border shift.
- **Error / Disabled:** Fault Coral owns errors; disabled controls reduce
  emphasis but keep their label and state readable.

### Navigation

Ordinary administration uses the shared sidebar. Vxpipe sits above the searchable
tenant picker. Production tenant links remain Calls, Flows, Services. The
Storybook fixtures extend that order with API Keys immediately below Services;
this fixture destination does not establish production API-key authoring.
Platform links remain Tenants, Roles, Users, Services. Omit unavailable
destinations and empty groups. My account and Logout occupy the bottom region. The selected tenant
stays visible when moving to platform pages within the same application; platform
scope is explicit in the page title. Switching tenants opens its dashboard.

Sidebar links are neutral at rest; hover and current-page states use the soft
neutral surface, with stronger text and weight for the current page. Preserve
`aria-current`, real link destinations and modifier-click behavior. Sidebar
links have a 40px minimum height; the picker has a 42px minimum height. The
searchable picker uses names and keys, a selected check, independent loading and
error states, and a footer leading to the appropriate tenant directory. Production
search is scoped and paginated by the server; the picker offers Load more tenants.

Keep one visible page title with local actions, plus a compact linked tenant
name/key context on tenant pages. Do not repeat the former app header, account
bar or sibling workspace tabs inside the sidebar shell. Retain local form back
links, filters and modal titles. Dashboard shortcuts precede a bounded recent-call
list; on phones each record puts identity above state and timestamp. Call IDs
wrap within the record, and new-tab inspector links announce their behavior.

At the phone breakpoint, Menu opens the same order in a modal drawer. Provide a
named close button, keyboard dismissal, visible focus and a skip-to-content
link. Navigation controls use a two-pixel semantic focus outline with a two-pixel
offset. Drawer entry lasts 160ms with ease-out only when reduced motion is not
requested. Picker depth is temporary (`0 10px 24px #0003`); core surfaces remain
flat. Application modals make the background navigation inert.

The flow editor and call inspector remain standalone. Public authentication
pages expose no private picker or menu. Voice and transfer samples share the
sidebar while retaining local media controls. Diagnostics keeps its LiveView
content independent of the React navigation island; its system dashboard retains
its own dependency-owned interface.

Tenant-scoped pages use `Tenant name › Section › Page` breadcrumbs above the
page content. Installation-wide pages use Settings as their root. Ancestors are
working return links and the current page is plain text. Do not duplicate this
navigation with a top-of-content Back button; keep required Cancel or return
actions alongside the form's actions below its content. Sidebar navigation and
Back controls between modal steps retain their separate roles. These changes
are currently previewed in Storybook; live navigation retains its prior behavior.

Tenant Integrations and Platform Integrations combine their connected inventory
and directory. Both default to Connected integrations. The category sidebar lists
Connected integrations, a separator, AI models and Telephony; tenant pages add a
separator, Calendar, CRM and Office suite. Each category has a distinct URL and
appears in the breadcrumb. Mobile category selection navigates to the same URLs.
Connected rows use the directory list style, grouped into AI services, Telephony
and MCPs. Platform Integrations shows platform-owned custom MCPs. Tenant Integrations
labels inherited MCP rows and opens them read-only.
Built-in service identities use locally bundled favicons from their official landing
HTML: scalable SVG first, otherwise the highest-resolution declared favicon.
Neutral frames preserve original colors in both themes; missing or failed images
use the same Plug placeholder rather than initials or invented brand styling.

The header places title, search and the permission-scoped Connect other MCP action in
that order on one desktop row. Narrow layouts stack these controls. The
Integrations breadcrumb returns to Connected integrations. Directory rows resolve
local saved state first: Connect when absent, Edit with a double checkmark when
connected, or Edit with an attention marker when reconnection is needed. Inherited
AI/telephony rows omit inherited-source labels. Inherited connection management
requires platform_services.write; tenant-owned connections follow tenant permissions.
Do not show Connect while connection status is unknown or unavailable.

AI/telephony category identities, adapters and credential forms belong to the
installed app. The API-consumption Storybook proposal uses hosted pages for native
and MCP listings; tenant MCP categories also come from that directory. On failure,
show installed AI/telephony rows, local connected inventory and tenant custom MCP
setup. Put the outage notice in a compact, softly tinted Fault Coral card with a
thin border below the category navigation, with “Showing built-in
AI and telephony services” underneath; on mobile it follows the category selector.
Keep recovery compact and retain the query on retry. Loading uses row/category
skeletons only for pending content; local connected inventory and built-in categories
remain usable. The loading preview resolves rather than staying permanently busy.
Preserve category URLs; names are display text and permanent IDs own identity.
The older cached-directory alternative is retained only for discussion. Current
behavior is documented in `docs/development/integrations-directory-consumption.md`;
production fetching, persistence and outbound OAuth remain unimplemented. Custom
MCP forms have no editable connection name. Listed MCPs use directory names,
endpoints and auth recipes; only required credentials or authorization are shown.
Custom MCPs retain URL/auth settings and use server-reported names. CIMD/DCR manage
callback metadata invisibly; show the callback only for manual client registration.
MCP management uses left-aligned Authentication and Tools tabs in a stable-height
dialog capped to the viewport. Name and close share the first header row;
account/workspace and the authentication-method tooltip occupy the second row. Edit credentials or
reconnect directly in Authentication, with Reconnect and Save changes inside that
tab content. Keep Disconnect and Close in a consistent modal footer across tabs.
Put refresh opposite Available tools, disable it and spin its icon while refreshing
(respecting reduced motion), then restore it without an extra success message.
Collapse it to an icon on mobile and scroll the tool list independently. Omit tenant scope
and tool-enablement explanations here. Optional directory setup notes appear above
a row of Setup and Documentation links in connect/authentication content; each
value is independent and missing values create no empty rows. Generated callback
URLs use a muted read-only surface while retaining text selection and copying.
Existing Console tokens and dialog patterns apply.

Integration search opens a distinct Search results URL and spans all categories:
MCPs, AI and telephony for tenants and platform settings. Category
navigation exits search. Remote results use Previous/Next, an explicit range and
server-issued cursors retained in the URL. Keep current rows during page loading
or failure and provide retry without discarding the query. The directory filters
unsupported integrations using the installation version before counting and
paging; it never offers unsupported native adapters as downloadable integrations.

Call details opens in a new tab as a standalone inspector. Its Storybook top bar
uses `Tenant name › Calls › Flow › Call details`; omit the flow segment
when it is unavailable. Do not add sibling workspace tabs. Keep call ID, version,
partial-history warning and live controls in the console's existing toolbar.
Retain the breadcrumbs on mobile and in loading/error states. The injected bar
has no bottom rule; keep the workbench boundary and active-view underline without
a full-width tab divider. Breadcrumb labels are capped at 38ch and can shrink
further on narrow screens; preserve the full label in the DOM and `title`.

- **Call workbench desktop:** Uppercase 12px mono tabs sit in a muted segmented track; the
  active tab returns to the base surface.
- **Call workbench mobile:** A 48px bottom bar exposes the four primary work areas as equal
  targets. Icons require accessible names even when visible labels are omitted.

### Data Matrices / Ledgers

- **Structure:** Collapse borders into one continuous surface. Use 12px uppercase
  mono headers, compact 14px rows, tabular numerals, and one-pixel cell dividers.
  Admin inventories have no outer box or contrasting panel fill. Keep one
  column-header separator; internal row separators use `--admin-row-line` at
  half the opacity of `--admin-line` in both themes.
- **Selection:** Use Selection Blue Soft across the selected row while retaining
  independent text and marker treatment for operational state.
- **Responsive behavior:** Preserve primary identity and state, then hide or
  reflow secondary fields. Truncate identifiers inside cells instead of widening
  the page.

### Status Rails and Readouts

Status rails are flat charcoal bands divided into compact readout cells. A
leading dot and soft halo communicate the primary state; the explicit status
title remains present. Section headings use Bench Label typography.
Human-readable row labels remain sans-serif, while values and identifiers use
telemetry mono. Use Signal Green, Fault Coral, Agent Violet, and Client Blue only
for their assigned semantics.

**The One State, One Signal Rule.** A control's color, label, icon, and disabled
treatment must agree about its operational state.

## Do's and Don'ts

### Do:

- **Do** build hierarchy from panels, alignment, tonal layers, and dividers.
- **Do** keep status colors tied to readiness, failure, agent, and client roles.
- **Do** use uppercase mono labels for terse categories and sans-serif type for
  readable instructions and actions.
- **Do** preserve the evidenced responsive model for each operator surface: the
  realtime workspace changes mode at 640px, while data workbenches reflow by
  760px.
- **Do** keep selected rows quiet enough that live, ended, and failed markers
  remain the strongest operational signals.
- **Do** bring new custom surfaces onto these tokens before treating them as
  design authority.

### Don't:

- **Don't** use unstyled browser-default controls or the former Room lifecycle
  slice bar as design-system evidence.
- **Don't** soften the console into consumer chat styling with plush message
  bubbles, oversized pills, or friendly gradient cards.
- **Don't** import decorative marketing treatments such as hero-scale type,
  ornamental glows, or gradient backdrops into operational screens.
- **Don't** nest decorative cards inside working panels.
- **Don't** use saturated color as ornament; every bright hue must communicate a
  defined state or identity.
- **Don't** solve narrow layouts with page-level horizontal scrolling; contain
  raw data locally and reflow or remove secondary fields.
