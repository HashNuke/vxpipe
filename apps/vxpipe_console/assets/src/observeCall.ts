import { Socket } from "phoenix";

export type ObserverEvent = "joined" | "changed" | "revoked" | "offline";

let shared: Socket | undefined;
let observers = 0;
const csrf = () => document.querySelector<HTMLMetaElement>('meta[name="csrf-token"]')?.content;

/** Phoenix owns transport retries and rejoins. Only a server-closed channel needs replacement. */
export function observeCall(tenant: string, callId: string, emit: (event: ObserverEvent) => void) {
  if (!csrf() || !window.WebSocket) return undefined;
  const socket = shared ??= new Socket("/call-observer", { params: () => ({ _csrf_token: csrf() }) });
  observers++;
  let stopped = false;
  let retry: number | undefined;
  const offline = () => { if (!stopped) emit("offline"); };
  let reconnect: number | undefined;
  const refs = [socket.onClose(event => {
    offline();
    if (event.code === 1000) {
      window.clearTimeout(reconnect);
      reconnect = window.setTimeout(() => {
        if (socket.connectionState() === "closed") {
          socket.disconnect(() => { if (!stopped) socket.connect(); });
        }
      }, 3000);
    }
  }), socket.onError(offline)];

  function subscribe() {
    const channel = socket.channel(`inspection:${tenant}:${callId}`);
    channel.on("changed", () => { if (!stopped) emit("changed"); });
    channel.on("revoked", () => { if (!stopped) emit("revoked"); });
    channel.on("interrupted", offline);
    channel.onError(offline);
    channel.onClose(() => {
      if (stopped) return;
      offline();
      retry = window.setTimeout(() => { current = subscribe(); }, 3000);
    });
    channel.join(5000).receive("ok", () => { if (!stopped) emit("joined"); })
      .receive("error", offline).receive("timeout", offline);
    return channel;
  }

  socket.connect();
  let current = subscribe();
  return () => {
    if (stopped) return;
    stopped = true;
    window.clearTimeout(retry);
    window.clearTimeout(reconnect);
    socket.off(refs);
    current.leave();
    if (--observers === 0) socket.disconnect();
  };
}
