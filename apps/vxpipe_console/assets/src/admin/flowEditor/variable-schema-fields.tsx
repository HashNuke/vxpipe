import { useId } from "react";
import { Plus, Trash2 } from "lucide-react";
import { Button } from "../components/ui/button";
import { Checkbox } from "../components/ui/checkbox";
import { Label } from "../components/ui/label";
import { ChoiceField, TextField } from "./editor-fields";
import { RenameField } from "./rename-field";
import { VariableEnumInput } from "./variable-enum-input";
import { variableType } from "./variable-enum-values";
import type { SourceIssue, VariableSchema, VariableType } from "./types";
const types: VariableType[] = ["string", "number", "integer", "boolean", "object", "array"];
type Props = { value: VariableSchema; onChange: (value: VariableSchema) => void; label: string; path: string[]; disabled?: boolean; issues?: SourceIssue[]; root?: boolean; required?: boolean; onRequiredChange?: (required: boolean) => void; hideProperties?: boolean; onRenameProperty?: (previous: string, next: string) => void; onRemoveProperty?: (key: string) => void };

/** Schema controls retain omitted keywords and every unedited nested schema. */
export function VariableSchemaFields({ value, onChange, label, path, disabled, issues, root, required, onRequiredChange, hideProperties, onRenameProperty, onRemoveProperty }: Props) {
  const base = variableType(value);
  function changeType(type: string) {
    const next = { ...value };
    if (type) next.type = type as VariableType;
    else delete next.type;
    if (type === "boolean" || type === "object") delete next.enum;
    if (type === "object" && base !== "object") next.additionalProperties ??= false;
    onChange(next);
  }
  const common = { disabled, issues };
  function patch(update: Partial<VariableSchema>) { onChange({ ...value, ...update }); }
  function remove(key: keyof VariableSchema) { const next = { ...value }; delete next[key]; onChange(next); }
  function renameProperty(previous: string, next: string) {
    if (previous === next) return;
    if (Object.hasOwn(value.properties ?? {}, next)) throw new Error("That field already exists.");
    if (onRenameProperty) onRenameProperty(previous, next);
    else onChange({ ...value, properties: Object.fromEntries(Object.entries(value.properties ?? {}).map(([key, schema]) => [key === previous ? next : key, schema])), ...(value.required ? { required: value.required.map((key) => key === previous ? next : key) } : {}) });
  }
  function removeProperty(key: string) {
    if (onRemoveProperty) onRemoveProperty(key);
    else {
      const properties = { ...value.properties }; delete properties[key];
      onChange({ ...value, properties, ...(value.required ? { required: value.required.filter((name) => name !== key) } : {}) });
    }
  }
  function addProperty() {
    let index = 1;
    while (Object.hasOwn(value.properties ?? {}, `field_${index}`)) index++;
    patch({ properties: { ...value.properties, [`field_${index}`]: { type: "string" } } });
  }
  return <VariableSchemaFieldsView {...common} {...{ label, path, root, required, onRequiredChange, base, changeType }}
    enumValues={value.enum} onEnum={values => values === undefined ? remove("enum") : patch({ enum: values })}
    properties={!hideProperties && (base === "object" || value.properties !== undefined || root) ? {
      add: addProperty,
      rows: Object.entries(value.properties ?? {}).map(([key, schema]) => ({
        key,
        rename: next => renameProperty(key, next),
        remove: () => removeProperty(key),
        field: (
          <VariableSchemaFields {...common} label={`${label} / ${key}`} path={[...path, "properties", key]} value={schema} onChange={(next) => patch({ properties: { ...value.properties, [key]: next } })}
            required={value.required?.includes(key) ?? false} onRequiredChange={(checked) => patch({ required: checked ? [...(value.required ?? []).filter((name) => name !== key), key] : (value.required ?? []).filter((name) => name !== key) })} />
        ),
      })),
    } : undefined}
    undeclared={(value.required ?? []).filter(key => !Object.hasOwn(value.properties ?? {}, key)).map(key => ({
      key,
      rename: next => patch({ required: value.required!.map(name => name === key ? next : name) }),
      remove: () => patch({ required: value.required!.filter(name => name !== key) }),
    }))}
    items={base === "array" || value.items !== undefined ? {
      defined: value.items !== undefined,
      toggle: () => value.items === undefined ? patch({ items: {} }) : remove("items"),
      field: value.items && <VariableSchemaFields {...common} label={`${label} / items`} path={[...path, "items"]} value={value.items} onChange={(items) => patch({ items })} />,
    } : undefined} />;
}

type FieldActions = { key: string; rename: (name: string) => void; remove: () => void };

export function VariableSchemaFieldsView({ label, path, disabled, issues, root, required, onRequiredChange,
  base, changeType, enumValues, onEnum, properties, undeclared, items }:
  Pick<Props, "label" | "path" | "disabled" | "issues" | "root" | "required" | "onRequiredChange"> & {
    base: ReturnType<typeof variableType>;
    changeType: (type: string) => void;
    enumValues?: VariableSchema["enum"];
    onEnum: (values: VariableSchema["enum"]) => void;
    properties?: { add: () => void; rows: Array<FieldActions & { field: React.ReactNode }> };
    undeclared: FieldActions[];
    items?: { defined: boolean; toggle: () => void; field: React.ReactNode };
  }) {
  const common = { disabled, issues };
  const enumHint = useId();
  const enumDisabled = base === "boolean" || base === "object";
  return <div className="min-w-0 space-y-4 empty:hidden">
    {!root && <>
      <ChoiceField {...common} layout="responsive-inline" labelClassName="sm:w-24" label={`${label} type`} displayLabel="Type" path={[...path, "type"]} value={base ?? ""}
        choices={[{ value: "", label: "Any type" }, ...types.map((type) => ({ value: type, label: type }))]}
        onChange={changeType} />
      <div className="space-y-4">
        {onRequiredChange && <Label className="gap-3 text-sm"><span className="w-24">Required?</span><Checkbox disabled={disabled} checked={required} aria-label={`${label} required`} onCheckedChange={(checked) => onRequiredChange(checked === true)} /></Label>}
        <Label className="gap-3 text-sm"><span className="w-24">Enum?</span><Checkbox disabled={disabled || enumDisabled} aria-describedby={enumDisabled ? enumHint : undefined} checked={enumValues !== undefined} aria-label={`${label} enum`} onCheckedChange={(checked) => onEnum(checked ? [] : undefined)} /></Label>
        {enumDisabled && <p className="text-xs text-muted-foreground" id={enumHint}>{base === "boolean" ? "Boolean variables already have two possible values." : "Object variables define their values through fields."} Enum is unavailable.</p>}
      </div>
      {!enumDisabled && enumValues !== undefined && <VariableEnumInput {...common} key={base ?? "any"} label={label} path={[...path, "enum"]} type={base} value={enumValues} onChange={onEnum} />}
    </>}
    {properties && <div className="space-y-3">
      {properties.rows.map(({ key, field, rename, remove }) => <div key={key} className="space-y-3 rounded-md border border-border/70 bg-card p-3">
        <div className="flex items-end gap-2"><div className="min-w-0 flex-1"><RenameField layout="responsive-inline" labelClassName="sm:w-24" name={key} label={`${label} / ${key} name`} displayLabel="Name" path={[...path, "properties", key, "$name"]} disabled={disabled} onRename={rename} /></div>
          <Button variant="ghost" size="icon" disabled={disabled} aria-label={`Remove ${label} / ${key}`} onClick={remove}><Trash2 /></Button></div>
        {field}
      </div>)}
      <Button variant="outline" size="sm" disabled={disabled} aria-label={`Add ${label} field`} onClick={properties.add}><Plus />Add field</Button>
    </div>}
    {undeclared.map(({ key, rename, remove }, index) => <div key={index} className="flex items-end gap-2">
      <TextField {...common} label={`${label} undeclared required field ${index + 1}`} path={[...path, "required"]} value={key} onChange={rename} />
      <Button variant="ghost" size="icon" disabled={disabled} aria-label={`Remove required ${key}`} onClick={remove}><Trash2 /></Button>
    </div>)}
    {items && <section className="space-y-3 border-t pt-3"><div className="flex items-center justify-between gap-2"><h3 className="text-sm font-medium">Array items</h3>
      <Button variant="ghost" size="sm" disabled={disabled} onClick={items.toggle}>{!items.defined ? "Define items" : "Clear items"}</Button></div>
      {items.field}
    </section>}
  </div>;
}
