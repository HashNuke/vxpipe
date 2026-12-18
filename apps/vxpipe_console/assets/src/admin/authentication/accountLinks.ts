import { UserRound, Users, ShieldCheck } from "lucide-react";
import { canReadUsers } from "./access";
import type { Role } from "./types";

export function accountLinks(role?: Role) {
  return [
    ...(role && canReadUsers(role)
      ? [{ path: "/users", label: "Users", icon: Users }]
      : []),
    ...(role?.kind
      ? [{ path: "/roles", label: "Roles", icon: ShieldCheck }]
      : []),
    { path: "/account", label: "Account", icon: UserRound },
  ];
}
