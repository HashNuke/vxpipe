import type { CallConsoleController } from "@vxpipe/core";

import type { FlowContext } from "./callTypes";
import type { TenantContext } from "./flowTypes";

type CallDetailsIdentity = {
  tenant: TenantContext;
  callId: string;
};

type KnownFlow = {
  flow: Pick<FlowContext, "id" | "name">;
  flowRevision: number;
};

type OptionalFlow = {
  flow: Pick<FlowContext, "id" | "name"> | null;
  flowRevision: number | null;
};

export type CallDetailsPageState = CallDetailsIdentity &
  (
    | (OptionalFlow & { status: "loading" })
    | (OptionalFlow & { status: "unavailable"; message: string })
    | (OptionalFlow & { status: "malformed"; message: string })
    | (KnownFlow & {
        status: "ready";
        controller: CallConsoleController;
        completeness: "complete" | "incomplete" | "unconfirmed";
      })
  );
