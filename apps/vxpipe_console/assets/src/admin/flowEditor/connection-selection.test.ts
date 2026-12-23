import { expect, test } from "vitest";
import { selectedConnection } from "./connection-selection";

test("the person keeps their ring time across phone services and drops it on WebRTC", () => {
  const prior = {service:"office",mode:"dial",number:"+15555550199",ring_timeout_ms:20000} as const;
  const phone = selectedConnection("transfer",prior,{service:"mobile"});
  expect(phone.ring_timeout_ms).toBe(20000);
  expect(selectedConnection("transfer",phone,{service:"web"})).not.toHaveProperty("ring_timeout_ms");
});
