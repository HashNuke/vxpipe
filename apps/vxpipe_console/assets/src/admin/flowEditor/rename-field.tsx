import { useEffect, useState } from "react";
import { TextField } from "./editor-fields";
import { useActionFailure } from "./action-failure-context";
export function RenameField({ name, label, displayLabel, placeholder, path, disabled, onRename, layout, labelClassName, normalize = (value) => value }: { name: string; label: string; displayLabel?: string; placeholder?: string; layout?: "stacked" | "inline" | "responsive-inline"; labelClassName?: string; path: string[]; disabled?: boolean; onRename: (name: string) => void; normalize?: (value: string) => string }) {
  const [draft, setDraft] = useState(name);
  const [error, setError] = useState("");
  const reportFailure = useActionFailure();
  useEffect(() => { setDraft(name); setError(""); }, [name]);
  function commit() {
    try {
      if (normalize(draft) === normalize(name)) {
        if (draft !== name) setDraft(name);
        setError("");
        return;
      }
      onRename(draft); setError("");
    }
    catch (error) { setError(error instanceof Error ? error.message : "That name could not be changed."); reportFailure("Couldn't rename. Check the name and try again."); }
  }
  return <div onBlur={commit} onKeyDown={(event) => {
    if (event.key === "Enter") { event.preventDefault(); commit(); }
    else if (event.key === "Escape") { event.preventDefault(); setDraft(name); setError(""); }
  }}>
    <TextField exactIssuePath layout={layout} labelClassName={labelClassName} label={label} displayLabel={displayLabel} placeholder={placeholder} path={path} disabled={disabled} value={draft} onChange={setDraft} />
    {error && <p role="alert" className="mt-1 text-xs text-destructive">{error}</p>}
  </div>;
}
