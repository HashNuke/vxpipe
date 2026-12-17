import type { ReactNode } from "react";
import type { WebhookClient } from "./webhook-client";
import type { SipChoice } from "../sipCredentials";
import type { IssueRequest } from "./issue-context";
import type { SourceDocument, SourceIssue, ToolSelection } from "./types";
export type InspectorProps = {
  document: SourceDocument;
  onChange: (document: SourceDocument, rename?: { previous: string; next: string }) => void;
  issues?: SourceIssue[];
  focusRequest?: IssueRequest;
};
export type NamedService = { key: string; name: string; provider?: "twilio" | "telnyx"; sip_credentials?: SipChoice[] };
export type PhoneNumber = { id: string; number: string; name: string; available: boolean; assignedTo: string[] };
export type PhoneNumberPage = { numbers: PhoneNumber[]; nextPage: string | null };
/**
 * Authorized number inventory for the editor. Used for incoming assignment
 * and for caller-ID mode on transfer dial legs. In caller-ID mode assigned
 * inbound numbers stay selectable (`available: false` still lists).
 */
export type PhoneNumberLoader = (service: string, search: string, page: string | null, signal: AbortSignal) => Promise<PhoneNumberPage>;
export type AsteriskAccount = {id:string; name:string; service:string; extension:string|null};
export type EditorLookups = {
  asteriskAccounts?: AsteriskAccount[];
  renderConnection?: (props: InspectorProps & { participantKey: string }) => ReactNode;
  phoneNumbers?: PhoneNumberLoader;
  telephonyServices: NamedService[];
  credentialNames: Record<string, string[]>;
  mcpIntegrations: string[];
  toolCatalog?: ToolCatalog;
};
export type AvailableTool = Pick<ToolSelection, "type" | "tool" | "integration"> & { description: string; registered_name?: string };
export type ToolCatalog = { webhooks?: WebhookClient; tools: AvailableTool[]; mcpAvailable: boolean; integrationLabels?: Record<string, string> };

export function integrationLabel(catalog: ToolCatalog, id: string) {
  const labels = catalog.integrationLabels;
  return labels && Object.hasOwn(labels, id) ? labels[id]! : id;
}
