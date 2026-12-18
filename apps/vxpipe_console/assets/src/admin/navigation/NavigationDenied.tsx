import { Button } from "../Button";

export function NavigationDenied({ onRetry }: { onRetry: () => void }) {
  return (
    <main>
      <h1>Access unavailable</h1>
      <p>Your current role does not allow this page.</p>
      <Button onClick={onRetry}>Try again</Button>
    </main>
  );
}
