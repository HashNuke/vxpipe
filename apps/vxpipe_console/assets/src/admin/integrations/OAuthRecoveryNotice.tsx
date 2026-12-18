import { Button } from "../Button";

export function OAuthRecoveryNotice({ notice, onRetry }: {
  notice: string | null;
  onRetry?: () => void;
}) {
  return <>
    {notice && <p className="mb-4" role="status">{notice}</p>}
    {onRetry && <Button className="mb-4" onClick={onRetry}>Retry recovery</Button>}
  </>;
}
