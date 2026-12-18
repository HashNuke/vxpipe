import { FormMessage } from "./FormField";
import { PageNotice } from "../PageNotice";

export function AccessStatus({ unavailable, statusLabel, unavailableTitle, unavailableMessage }: {
  unavailable: boolean;
  statusLabel: string;
  unavailableTitle: string;
  unavailableMessage: string;
}) {
  return unavailable
    ? <AccessUnavailable title={unavailableTitle} message={unavailableMessage} />
    : <AccessLoading statusLabel={statusLabel} />;
}

export function AccessUnavailable({ title, message }: { title: string; message: string }) {
  return <main className="access-page"><PageNotice kind="unavailable" title={title} message={message} /></main>;
}

export function AccessLoading({ statusLabel }: { statusLabel: string }) {
  return <main className="access-page" role="status">{statusLabel}</main>;
}

export function InstallationStatus({ unavailable }: { unavailable: boolean }) {
  return <div className="access-ui"><AccessLoading statusLabel={unavailable
    ? "Installation settings could not be loaded."
    : "Loading installation settings…"} /></div>;
}

export function LogoutError({ message }: { message: string }) {
  return <div className="access-page"><FormMessage error>{message}</FormMessage></div>;
}
