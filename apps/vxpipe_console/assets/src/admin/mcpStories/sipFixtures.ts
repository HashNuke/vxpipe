export type SipPreview = "saved" | "empty" | "add";
export type SipLogin = { id: string; username: string; flows: number };
export type SipSettings = {
  initial?: SipPreview;
  logins: SipLogin[];
  onChange: (items: SipLogin[]) => void;
};

export const demoSipLogins: SipLogin[] = [
  { id: "support", username: "demoSupport", flows: 2 },
  { id: "sales", username: "demoSales", flows: 0 },
];
