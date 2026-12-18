/** Keep the requested intermediate state visible for as long as the story is mounted. */
export function pendingResponse(signal?: AbortSignal | null): Promise<Response> {
  return new Promise((_, reject) => {
    const cancel = () => reject(new DOMException("Cancelled", "AbortError"));
    if (signal?.aborted) cancel();
    else signal?.addEventListener("abort", cancel, { once: true });
  });
}
