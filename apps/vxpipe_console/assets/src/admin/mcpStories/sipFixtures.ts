import type { SipLogin } from "../sipCredentials";
export type { SipLogin };
export type SipPreview = "saved" | "empty" | "add";
export type SipSettings = {
  initial?: SipPreview;
  logins: SipLogin[];
  onChange: (items: SipLogin[]) => void;
};

export const demoSipLogins: SipLogin[] = [
  { id: "support", username: "demoSupport", flows: 2 },
  { id: "sales", username: "demoSales", flows: 0 },
];
