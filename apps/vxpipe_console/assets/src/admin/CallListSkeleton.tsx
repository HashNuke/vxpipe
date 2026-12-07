export function CallListSkeleton() {
  return (
    <div
      aria-label="Loading calls"
      className="overflow-x-auto animate-pulse motion-reduce:animate-none"
      role="status"
    >
      <span className="sr-only">Loading calls</span>
      <div className="min-w-[840px]">
        <div className="h-10 border-b border-[var(--admin-line)] bg-[var(--admin-panel)]" />
        {[0, 1, 2, 3].map((row) => (
          <div
            className="grid grid-cols-[minmax(165px,0.75fr)_minmax(250px,1.25fr)_104px_210px_16px] gap-4 border-b border-[var(--admin-line)] px-4 py-5"
            key={row}
          >
            <span className="h-4 w-2/3 bg-[var(--admin-soft)]" />
            <span className="h-4 w-20 bg-[var(--admin-soft)]" />
            <span className="h-4 w-20 bg-[var(--admin-soft)]" />
            <span className="h-4 w-20 bg-[var(--admin-soft)]" />
            <span className="h-4 w-4 bg-[var(--admin-soft)]" />
          </div>
        ))}
      </div>
    </div>
  );
}
