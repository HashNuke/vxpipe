import type { PhoneNumberLoader, PhoneNumber } from "./inspectorTypes";
const numbers: PhoneNumber[] = [
  { id: "demo-1", number: "+15550001000", name: "Reception", available: true, assignedTo: [] },
  { id: "demo-2", number: "+15550002000", name: "Support", available: false, assignedTo: ["Support desk"] },
  { id: "demo-3", number: "+15550003000", name: "Appointments", available: true, assignedTo: [] },
  { id: "demo-4", number: "+15550004000", name: "Billing", available: true, assignedTo: [] },
];
// Storybook data only; the live editor uses createEditorApi.phoneNumbers.
function inventory(items: PhoneNumber[], pageSize: number): PhoneNumberLoader {
  return async (_service, search, page, signal) => {
    if (signal.aborted) throw new DOMException("Aborted", "AbortError");
    const results = items.filter(item => `${item.number} ${item.name}`.toLowerCase().includes(search.toLowerCase()));
    const offset = page ? Number(page) : 0;
    const end = offset + pageSize;
    return { numbers: results.slice(offset, end), nextPage: end < results.length ? String(end) : null };
  };
}

export const storyPhoneNumbers = inventory(numbers, 3);
export const manyStoryPhoneNumbers = inventory([
  ...numbers,
  ...["North", "South", "East", "West", "Central", "Riverside", "Hillcrest", "Parkside"].flatMap((clinic, index) =>
    numbers.map((item, line) => ({
      ...item, id: `${clinic}-${item.id}`, name: `${clinic} ${item.name}`,
      number: `+1555010${index + 1}00${line + 1}`,
    })),
  ),
], 20);
export const emptyStoryPhoneNumbers: PhoneNumberLoader = async () => ({ numbers: [], nextPage: null });
export const occupiedStoryPhoneNumbers: PhoneNumberLoader = async () => ({ numbers: numbers.slice(0, 3).map((item) => ({ ...item, available: false, assignedTo: ["Published flow"] })), nextPage: null });

export const storyTelnyx = { key: "telnyx", name: "Telnyx", provider: "telnyx" as const, sip_credentials: [
    { id: "11111111-1234-4321-8000-098765432100", username: "demoSupport", service: "support" },
    { id: "22222222-1234-4321-8000-098765432100", username: "demoSales", service: "sales" },
  ] };

export const storyTwilio = { key: "twilio", name: "Twilio", provider: "twilio" as const };
export const storyTwilioNumbers = inventory([
  { id: "twilio-1", number: "+12025550144", name: "Circulation", available: true, assignedTo: [] },
  { id: "twilio-2", number: "+12025550145", name: "Reference desk", available: true, assignedTo: [] },
], 3);
