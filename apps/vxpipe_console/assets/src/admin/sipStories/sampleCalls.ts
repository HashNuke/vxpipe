const samples = [
  {
    incoming: true,
    remote: "1001",
    account: "Library",
    extension: "2001",
    flow: "Library enquiries",
    time: "15:15:08",
    seconds: 100,
    id: "cal_8f2093e1",
  },
  {
    incoming: false,
    remote: "1001",
    account: "Library",
    extension: "2001",
    flow: "Renewal reminders",
    time: "14:46:50",
    seconds: 42,
    id: "cal_3de5a8b7",
  },
  {
    incoming: true,
    remote: "1042",
    account: "Reception",
    extension: "2002",
    flow: "Front desk",
    time: "13:04:59",
    seconds: 190,
    id: "cal_bc320d7f",
  },
  {
    incoming: false,
    remote: "0036",
    account: "Reception",
    extension: "2002",
    flow: "Staff callback",
    time: "12:58:10",
    seconds: 68,
    id: "cal_809b2efa",
  },
  {
    incoming: true,
    remote: "Withheld",
    account: "Library",
    extension: "2001",
    flow: "Library enquiries",
    time: "11:07:45",
    seconds: 131,
    id: "cal_19c3a5bd",
  },
];

export const calls = samples.map(call => ({
  ...call,
  local: `${call.account} · ${call.extension}`,
  flowId: call.flow.toLowerCase().replaceAll(" ", "-"),
  createdAt: `2026-12-17T${call.time}.000Z`,
}));

export type SampleCall = (typeof calls)[number];

export const directoryCalls: SampleCall[] = ["1001", "1002"].map((remote, index) => ({
  ...calls[0],
  id: "018f27cb-6f87-7d1c-a61f-8873cb66734" + index,
  incoming: index === 0,
  remote,
  seconds: 79,
  time: "02:20:00",
  createdAt: "2026-09-17T02:20:00.000Z",
  flowId: "1",
}));
