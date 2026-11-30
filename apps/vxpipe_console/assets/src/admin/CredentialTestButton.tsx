import { CircleAlert, LoaderCircle } from "lucide-react";
import type { ComponentProps } from "react";

import { Button } from "./Button";

export function CredentialTestButton({
  testing,
  unavailable = false,
  connection = false,
  ...props
}: Omit<ComponentProps<typeof Button>, "children" | "variant"> & {
  testing: boolean;
  unavailable?: boolean;
  connection?: boolean;
}) {
  const subject = connection ? "connection" : "credentials";

  return (
    <Button
      {...props}
      type="button"
      aria-label={`${testing ? "Testing" : "Test"} ${subject}`}
    >
      <span className="flex items-center whitespace-nowrap">
        <span
          aria-hidden="true"
          className={`shrink-0 overflow-hidden transition-[width] duration-150 motion-reduce:transition-none ${testing || unavailable ? "w-6" : "w-0"}`}
        >
          {unavailable ? <CircleAlert size={16} className="text-[var(--admin-red)]" /> : null}
          {testing ? <LoaderCircle size={16} className="animate-spin motion-reduce:animate-none" /> : null}
        </span>
        <span className="setup-test-full">Test {subject}</span>
        <span aria-hidden="true" className="setup-test-short">Test</span>
      </span>
    </Button>
  );
}
