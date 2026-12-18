import { useEffect, type ReactNode } from "react";
import { MemoryRouter, Route, Routes, useLocation } from "react-router";

function DashboardDestination({ onNavigate }: { onNavigate: (path: string) => void }) {
  const { pathname } = useLocation();
  useEffect(() => onNavigate(pathname), [onNavigate, pathname]);
  return null;
}

export function DirectoryRouter({ path, onNavigate, children }: {
  path: string; onNavigate: (path: string) => void; children: ReactNode;
}) {
  return <MemoryRouter initialEntries={[path]}>
    <Routes>
      <Route path="/t/:tenant/dashboard" element={<DashboardDestination onNavigate={onNavigate} />} />
      <Route path="*" element={children} />
    </Routes>
  </MemoryRouter>;
}
