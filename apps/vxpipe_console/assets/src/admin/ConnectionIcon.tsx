/** Decorative fallback when an integration has no provider artwork. */
export function ConnectionIcon({ size }: { size: number }) {
  return (
    <svg aria-hidden="true" width={size} height={size} viewBox="0 0 40 40" fill="none">
      <g stroke="currentColor" strokeWidth="2.4" strokeLinecap="round" strokeLinejoin="round">
        <path d="M14 12V5a1 1 0 0 1 2 0v7m8 0V5a1 1 0 0 1 2 0v7M20 30v2a4 4 0 0 1-4 4h-3" />
        <path d="M7 15a4 4 0 0 1 4-4h18a4 4 0 0 1 4 4v4a11 11 0 0 1-11 11h-4A11 11 0 0 1 7 19z" fill="#70d7be" />
      </g>
      <g fill="#123d38">
        <circle cx="14.5" cy="18.5" r="1.65" />
        <circle cx="25.5" cy="18.5" r="1.65" />
      </g>
      <path d="M17 22q3 4 6 0" stroke="#123d38" strokeWidth="2" strokeLinecap="round" />
    </svg>
  );
}
