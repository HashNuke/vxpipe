import type { PromptMention, ToolMentionTarget } from "./types";
import { sameToolTarget, type PromptToolOption } from "./prompt-tools";
import { createPortal } from "react-dom";
import { useLayoutEffect, useEffect, useMemo, useRef, useState } from "react";
import { AtSign, Bot, Braces, Info, User, Wrench } from "lucide-react";
import {
  findLiteralRanges,
  findParticipantTrigger,
  findVariableTrigger,
  formatVariableReference,
  type Trigger,
} from "./prompt-mentions";
import { parseMarkdown } from "./prompt-markdown";
import { Button } from "../components/ui/button";
import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "../components/ui/tooltip";
import {
  applyProjectedEdit,
  applyTextareaEdit,
  createPromptHistory,
  detachMention,
  insertMentionAtProjectedSelection,
  isInsideSpan,
  mapSourceCaretToProjected,
  mentionsEqual,
  normalizeSpansForTextarea,
  normalizeTextareaText,
  normalizedToProjectedOffset,
  projectPrompt,
  projectedToNormalizedOffset,
  recordPromptHistory,
  selectedAuthoredText,
  type ProjectedModel,
} from "./prompt-editor-transactions";


export type TransferOption = { ref: string; label: string; kind?: "human" | "agent" };
export type VariableOption = { section: string; field: string; expression?: string };

type MentionTrigger = Trigger & { kind: "mention" | "variable" };

type Props = {
  liquidBriefing?: boolean;
  value: string;
  mentions: PromptMention[];
  readOnly: boolean;
  onCommit: (prompt: string, mentions: PromptMention[]) => void;
  transferOptions: TransferOption[];
  toolOptions?: PromptToolOption[];
  variableOptions: VariableOption[];
  getDisplayLabel?: (mention: PromptMention) => string;
  id?: string;
  invalid?: boolean;
  describedBy?: string;
};

function isReadableFactory(options: VariableOption[]) {
  const readable = new Set(options.map((option) => `${option.section}\u0000${option.field}`));
  return (section: string, field: string) => readable.has(`${section}\u0000${field}`);
}

function clamp(n: number, min: number, max: number) {
  if (!Number.isFinite(n)) return min;
  return Math.max(min, Math.min(n, max));
}

/**
 * Keeps the mention picker inside the nearest containing dialog (Radix
 * Sheet/Dialog) so modal focus trapping and stacking keep the visible
 * options tappable. Falls back to the document body outside dialogs.
 */
function resolvePickerPortalTarget(anchor: HTMLElement | null | undefined): HTMLElement {
  const dialog = anchor?.closest?.("[role=dialog]") as HTMLElement | null;
  if (dialog) return dialog;
  return document.body;
}

function MentionRows({
  listboxId, clampedIndex, transfers, tools, transferOffset, onTransfer, onTool,
}: {
  listboxId: string;
  clampedIndex: number;
  transfers: TransferOption[];
  tools: PromptToolOption[];
  transferOffset: number;
  onTransfer: (ref: string, label: string) => void;
  onTool: (ref: string, label: string, target: ToolMentionTarget) => void;
}) {
  const rowClass = (active: boolean) =>
    `flex w-full items-center gap-2 px-3 py-2 text-left text-sm hover:bg-accent ${active ? "bg-accent" : ""}`;
  // Duplicate visible labels share the same dotted text; the menu alone
  // disambiguates with the local alias while badges keep the bare label.
  const labelCounts = new Map<string, number>();
  for (const option of transfers) labelCounts.set(option.label, (labelCounts.get(option.label) ?? 0) + 1);
  for (const option of tools) labelCounts.set(option.label, (labelCounts.get(option.label) ?? 0) + 1);
  return (
    <>
      {transfers.map((option, index) => {
        const flat = transferOffset + index;
        const duplicate = (labelCounts.get(option.label) ?? 0) > 1;
        return (
          <button key={`participant:${option.ref}`} id={`${listboxId}-opt-${flat}`} type="button" tabIndex={-1} role="option"
            aria-selected={flat === clampedIndex} aria-describedby={`${listboxId}-kind-participant`}
            aria-label={duplicate ? `@${option.label} (${option.ref})` : `@${option.label}`}
            className={rowClass(flat === clampedIndex)}
            onMouseDown={(event) => { event.preventDefault(); onTransfer(option.ref, option.label); }}
            onClick={() => onTransfer(option.ref, option.label)}>
            {option.kind === "agent"
              ? <Bot className="h-4 w-4 shrink-0" aria-hidden="true" />
              : <User className="h-4 w-4 shrink-0" aria-hidden="true" />}
            <span>{option.label}</span>
            {duplicate ? <span className="text-xs text-muted-foreground">{option.ref}</span> : null}
          </button>
        );
      })}
      {tools.map((option, index) => {
        const flat = transferOffset + transfers.length + index;
        const duplicate = (labelCounts.get(option.label) ?? 0) > 1;
        return (
          <button key={`tool:${option.ref}`} id={`${listboxId}-opt-${flat}`} type="button" tabIndex={-1} role="option"
            aria-selected={flat === clampedIndex} aria-describedby={`${listboxId}-kind-tool`}
            aria-label={duplicate ? `@${option.label} (${option.ref})` : `@${option.label}`}
            className={rowClass(flat === clampedIndex)}
            onMouseDown={(event) => { event.preventDefault(); onTool(option.ref, option.label, option.target); }}
            onClick={() => onTool(option.ref, option.label, option.target)}>
            <Wrench className="h-4 w-4 shrink-0" aria-hidden="true" />
            <span>{option.label}</span>
            {duplicate ? <span className="text-xs text-muted-foreground">{option.ref}</span> : null}
          </button>
        );
      })}
    </>
  );
}

export function PromptEditor({ liquidBriefing = false, value, mentions, readOnly, onCommit, transferOptions, toolOptions = [], variableOptions, getDisplayLabel, id, invalid, describedBy }: Props) {
  const textareaRef = useRef<HTMLTextAreaElement>(null);
  const highlightRef = useRef<HTMLDivElement>(null);
  const editorRef = useRef<HTMLDivElement>(null);
  const listRef = useRef<HTMLDivElement>(null);
  const [menu, setMenu] = useState<null | "transfer" | "tool" | "variable">(null);
  const [trigger, setTrigger] = useState<MentionTrigger | null>(null);
  const [activeIndex, setActiveIndex] = useState(0);
  const [announcement, setAnnouncement] = useState("");
  const [pickerPortalTarget, setPickerPortalTarget] = useState<HTMLElement | null>(null);
  const [briefingHintOpen, setBriefingHintOpen] = useState(false);

  const label = liquidBriefing ? "Private briefing" : "Prompt";
  const inputId = id ?? "prompt-editor";
  const listboxId = `${inputId}-listbox`;
  const boundId = `${inputId}-bound`;
  const isReadable = useMemo(() => liquidBriefing ? () => false : isReadableFactory(variableOptions), [liquidBriefing, variableOptions]);
  const allowedRefs = useMemo(() => new Set(transferOptions.map((option) => option.ref)), [transferOptions]);
  const toolOptionByRef = useMemo(() => new Map(toolOptions.map((option) => [option.ref, option])), [toolOptions]);

  const compositionRange = useRef<{ start: number; end: number } | null>(null);
  const [compositionText, setCompositionText] = useState<string | null>(null);
  const [protectedMenu, setProtectedMenu] = useState(false);
  const pendingEditRef = useRef<{ before: string; preStart: number; preEnd: number; inputType: string; data: string | null } | null>(null);
  const lastSelRef = useRef<{ start: number; end: number } | null>(null);
  const pendingCaretRef = useRef<number | null>(null);
  const undoingRef = useRef(false);
  // Dismiss suppression: Escape or pointer/focus dismiss records the exact
  // value+caret so the synthetic select from keyup (or a focus return) does
  // not reopen until the next actual edit or caret movement.
  const suppressRef = useRef<{ value: string; caret: number } | null>(null);
  const [caretPos, setCaretPos] = useState<number | null>(null);
  const historyRef = useRef<{ entries: { prompt: string; mentions: PromptMention[] }[]; index: number } | null>(null);
  if (historyRef.current === null) {
    historyRef.current = createPromptHistory(value, mentions);
  }

  const model: ProjectedModel = useMemo(
    () => projectPrompt(value, mentions, getDisplayLabel),
    [value, mentions, getDisplayLabel],
  );
  const projected = model.projected;
  const spans = model.spans;
  const textareaValue = useMemo(() => normalizeTextareaText(projected), [projected]);
  const textareaSpans = useMemo(() => normalizeSpansForTextarea(spans, projected), [spans, projected]);

  const segments = useMemo(() => {
    const parts: { text: string; key: string; mention?: PromptMention; display?: string; resolved?: boolean }[] = [];
    let cursor = 0;
    for (const span of textareaSpans) {
      if (span.projectedStart > cursor) {
        parts.push({ text: textareaValue.slice(cursor, span.projectedStart), key: `t-${cursor}` });
      }
      const stored = span.mention;
      const resolved =
        stored.kind === "participant"
          ? allowedRefs.has(stored.participant_ref)
          : stored.kind === "tool"
            ? (() => {
              const current = toolOptionByRef.get(stored.tool_ref);
              // A reused alias with a different target is stale: identity is
              // structural, not the alias alone.
              return current ? sameToolTarget(current.target, stored.target) : false;
            })()
            : isReadable(stored.section, stored.field);
      parts.push({ text: span.display, key: `m-${span.projectedStart}`, mention: stored, display: span.display, resolved });
      cursor = span.projectedEnd;
    }
    if (cursor < textareaValue.length) parts.push({ text: textareaValue.slice(cursor), key: `t-${cursor}` });
    if (!parts.length) parts.push({ text: "", key: "empty" });
    return parts;
  }, [textareaValue, textareaSpans, allowedRefs, toolOptionByRef, isReadable]);

  useEffect(() => {
    const history = historyRef.current!;
    const current = history.entries[history.index];
    if (!current || current.prompt !== value || !mentionsEqual(current.mentions, mentions)) {
      historyRef.current = createPromptHistory(value, mentions);
    }
  }, [value, mentions]);

  useEffect(() => { setActiveIndex(0); }, [trigger?.query, trigger?.kind, menu]);

  const syncScroll = () => {
    const area = textareaRef.current;
    const highlight = highlightRef.current;
    if (area && highlight) { highlight.scrollTop = area.scrollTop; highlight.scrollLeft = area.scrollLeft; }
  };

  useEffect(() => { syncScroll(); });

  // Apply a pending caret after the textarea value commits. This replaces the
  // previous requestAnimationFrame caret fixup so Tab (or a dialog focus trap)
  // keeps focus instead of being pulled back into the textarea a frame later.
  useLayoutEffect(() => {
    if (pendingCaretRef.current === null) return;
    const area = textareaRef.current;
    if (!area || !area.isConnected) return;
    try { area.setSelectionRange(pendingCaretRef.current, pendingCaretRef.current); } catch { /* noop */ }
    pendingCaretRef.current = null;
    lastSelRef.current = { start: area.selectionStart ?? 0, end: area.selectionEnd ?? 0 };
    syncScroll();
  }, [textareaValue]);

  const measureAnchor = () => {
    const area = textareaRef.current;
    const overlay = highlightRef.current;
    const list = listRef.current;
    if (!area || !overlay || !list) return;
    const field = area.getBoundingClientRect();
    let x = field.left + 12;
    let y = field.top + 10;
    let remaining = area.selectionStart;
    const walker = document.createTreeWalker(overlay, NodeFilter.SHOW_TEXT);
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      const length = node.textContent?.length ?? 0;
      if (remaining > length) { remaining -= length; continue; }
      const range = document.createRange();
      range.setStart(node, remaining);
      range.collapse(true);
      const rect = range.getBoundingClientRect?.();
      // Real caret measurement from the highlight mirror keeps the popup
      // anchored to the visible caret, not the field corner.
      if (rect?.height) { x = rect.left; y = rect.top; }
      break;
    }
    const margin = 6;
    const viewport = document.documentElement;
    const width = viewport.clientWidth || window.innerWidth;
    const height = viewport.clientHeight || window.innerHeight;
    const line = parseFloat(getComputedStyle(area).lineHeight) || 20;
    const below = Math.min(field.bottom, Math.max(field.top, y + line)) + 3;
    const above = Math.max(field.top, Math.min(field.bottom, y)) - 3;
    const roomBelow = height - below - margin;
    const roomAbove = above - margin;
    const upwards = roomBelow < Math.min(list.scrollHeight, 224) && roomAbove > roomBelow;
    list.style.maxHeight = `${Math.max(1, Math.min(224, upwards ? roomAbove : roomBelow))}px`;
    const viewportLeft = clamp(x, margin, width - list.offsetWidth - margin);
    const viewportTop = clamp(upwards ? above - list.offsetHeight : below, margin, height - list.offsetHeight - margin);
    const target = resolvePickerPortalTarget(area);
    if (target === document.body) {
      list.style.position = "fixed";
      list.style.left = `${viewportLeft}px`;
      list.style.top = `${viewportTop}px`;
      return;
    }
    // Inside a dialog the popup shares the dialog stacking context so taps
    // hit the option instead of the textarea. A transformed ancestor makes
    // fixed positioning relative to that ancestor, so anchor with absolute
    // coordinates relative to the dialog padding box. Both rects are
    // viewport-relative, so their difference survives translations and
    // preserves the viewport bounds clamp.
    const targetRect = target.getBoundingClientRect();
    const borderX = target.clientLeft ?? 0;
    const borderY = target.clientTop ?? 0;
    list.style.position = "absolute";
    list.style.left = `${viewportLeft - (targetRect.left + borderX)}px`;
    list.style.top = `${viewportTop - (targetRect.top + borderY)}px`;

  };

  const matchesTool = (query: string) => {
    const needle = query.trim().toLowerCase();
    if (!needle) return toolOptions;
    return toolOptions.filter((option) => {
      if (option.label.toLowerCase().includes(needle) || option.ref.toLowerCase().includes(needle)) return true;
      const target = option.target;
      // MCP rows also match the connection id, the remote tool name and the
      // full dotted label, so `@create_tasks` finds the right connection.
      if (target.type === "mcp") {
        return target.integration.toLowerCase().includes(needle) || target.tool.toLowerCase().includes(needle);
      }
      return target.type !== "participant_transfer" && target.tool.toLowerCase().includes(needle);
    });
  };

  const refreshTrigger = (text: string, caret: number) => {
    if (readOnly || compositionRange.current) { setTrigger(null); return; }
    // Suppressed dismiss: ignore the redundant select/focus refresh that
    // React synthesizes from Escape keyup until the value or caret moves.
    const suppressed = suppressRef.current;
    if (suppressed && suppressed.value === text && suppressed.caret === caret) return;
    if (suppressed) suppressRef.current = null;
    const doc = parseMarkdown(text);
    const variable = findVariableTrigger(text, caret, doc);
    if (variable) {
      // Never reopen on an already-bound occurrence.
      const caretInSpan = textareaSpans.some((s) => caret > s.projectedStart && caret < s.projectedEnd);
      if (caretInSpan || isInsideSpan(textareaSpans, variable.start)) { setTrigger(null); return; }
      setTrigger({ ...variable, kind: "variable" });
      setMenu(null);
      return;
    }
    const participant = findParticipantTrigger(text, caret, doc);
    if (participant && !liquidBriefing) {
      // Already-bound "@Label" must not reopen the picker.
      if (isInsideSpan(textareaSpans, participant.start)) { setTrigger(null); return; }
      if (textareaSpans.some((s) => caret > s.projectedStart && caret < s.projectedEnd)) { setTrigger(null); return; }
      setTrigger({ ...participant, kind: "mention" });
      setMenu(null);
      return;
    }
    setTrigger(null);
  };

  const pushHistory = (prompt: string, nextMentions: PromptMention[]) => {
    recordPromptHistory(historyRef.current!, prompt, nextMentions);
  };

  const commitSource = (nextPrompt: string, nextMentions: PromptMention[], projectedCaret: number | null, announce?: string) => {
    if (nextPrompt === value && mentionsEqual(nextMentions, mentions)) {
      if (projectedCaret !== null) pendingCaretRef.current = projectedCaret;
      return;
    }
    if (!undoingRef.current) pushHistory(nextPrompt, nextMentions);
    if (announce) setAnnouncement(announce);
    if (projectedCaret !== null) pendingCaretRef.current = projectedCaret;
    onCommit(nextPrompt, nextMentions);
    // Picker state is already synchronous: edits refresh from the new text in
    // editTextarea, while insertions explicitly close the picker before this
    // commit. Do not re-derive the trigger here from stale spans on a later
    // frame, and do not steal focus (Tab must keep focus where it moved).
  };

  const currentProjectedSelection = (): { start: number; end: number } => {
    const area = textareaRef.current;
    if (area && document.activeElement === area) {
      return { start: area.selectionStart ?? textareaValue.length, end: area.selectionEnd ?? textareaValue.length };
    }
    if (lastSelRef.current) {
      return {
        start: clamp(lastSelRef.current.start, 0, textareaValue.length),
        end: clamp(lastSelRef.current.end, 0, textareaValue.length),
      };
    }
    return { start: textareaValue.length, end: textareaValue.length };
  };

  const selectionIsProtected = (start: number, end: number): boolean => {
    if (!textareaValue) return false;
    const ranges = findLiteralRanges(textareaValue);
    if (!ranges.length) return false;
    const a = Math.min(start, end);
    const b = Math.max(start, end);
    if (a === b) return ranges.some((r) => a > r.start && a < r.end);
    return ranges.some((r) => a < r.end && b > r.start);
  };

  const insertTransfer = (ref: string, label: string) => {
    if (readOnly) return;
    suppressRef.current = null;
    const sel = currentProjectedSelection();
    if (selectionIsProtected(sel.start, sel.end)) {
      setAnnouncement("Mentions are not available inside code.");
      return;
    }
    const activeTrigger: Trigger | null = trigger?.kind === "mention" ? trigger : null;
    // When the picker was opened from the toolbar there is no "@" trigger;
    // insert purely at the current selection so the next character survives.
    const start = activeTrigger ? activeTrigger.start : sel.start;
    const end = activeTrigger ? activeTrigger.start + 1 + activeTrigger.query.length : sel.end;
    const startProj = normalizedToProjectedOffset(projected, start);
    const endProj = normalizedToProjectedOffset(projected, end);
    const authored = `@participant:${ref}`;
    const result = insertMentionAtProjectedSelection({
      sourceBefore: value,
      mentionsBefore: mentions,
      spansBefore: spans,
      selStart: startProj,
      selEnd: endProj,
      authored,
      mention: { kind: "participant", participant_ref: ref, syntax: "qualified", text: authored },
      trailingSpace: true,
    });
    const nextModel = projectPrompt(result.prompt, result.mentions, getDisplayLabel);
    const projCaret = mapSourceCaretToProjected(result.sourceCaret, nextModel.spans);
    const caret = projectedToNormalizedOffset(nextModel.projected, projCaret);
    setTrigger(null); setMenu(null);
    commitSource(result.prompt, result.mentions, caret, `Inserted ${label}.`);
  };

  const insertTool = (ref: string, label: string, target: ToolMentionTarget) => {
    if (readOnly) return;
    suppressRef.current = null;
    const sel = currentProjectedSelection();
    if (selectionIsProtected(sel.start, sel.end)) {
      setAnnouncement("Mentions are not available inside code.");
      return;
    }
    const activeTrigger: Trigger | null = trigger?.kind === "mention" ? trigger : null;
    const start = activeTrigger ? activeTrigger.start : sel.start;
    const end = activeTrigger ? activeTrigger.start + 1 + activeTrigger.query.length : sel.end;
    const startProj = normalizedToProjectedOffset(projected, start);
    const endProj = normalizedToProjectedOffset(projected, end);
    const authored = `@tool:${ref}`;
    const result = insertMentionAtProjectedSelection({
      sourceBefore: value,
      mentionsBefore: mentions,
      spansBefore: spans,
      selStart: startProj,
      selEnd: endProj,
      authored,
      mention: { kind: "tool", tool_ref: ref, target, text: authored },
      trailingSpace: true,
    });
    const nextModel = projectPrompt(result.prompt, result.mentions, getDisplayLabel);
    const projCaret = mapSourceCaretToProjected(result.sourceCaret, nextModel.spans);
    const caret = projectedToNormalizedOffset(nextModel.projected, projCaret);
    setTrigger(null); setMenu(null);
    commitSource(result.prompt, result.mentions, caret, `Inserted tool ${label}.`);
  };

  const insertVariable = ({ section, field, expression }: VariableOption) => {
    if (readOnly) return;
    suppressRef.current = null;
    const sel = currentProjectedSelection();
    if (selectionIsProtected(sel.start, sel.end)) {
      setAnnouncement("Mentions are not available inside code.");
      return;
    }
    const activeTrigger: Trigger | null = trigger?.kind === "variable" ? trigger : null;
    const start = activeTrigger ? activeTrigger.start : sel.start;
    const end = activeTrigger ? activeTrigger.start + 2 + activeTrigger.query.length : sel.end;
    if (liquidBriefing && expression) {
      const token = `{{ ${expression} }}`;
      const from = normalizedToProjectedOffset(value, start);
      const to = normalizedToProjectedOffset(value, end);
      setTrigger(null); setMenu(null);
      commitSource(value.slice(0, from) + token + value.slice(to), [], start + token.length, `Inserted ${expression}.`);
      return;
    }
    const authored = formatVariableReference(section, field);
    const startProj = normalizedToProjectedOffset(projected, start);
    const endProj = normalizedToProjectedOffset(projected, end);
    const result = insertMentionAtProjectedSelection({
      sourceBefore: value,
      mentionsBefore: mentions,
      spansBefore: spans,
      selStart: startProj,
      selEnd: endProj,
      authored,
      mention: { kind: "variable", section, field, text: authored },
      trailingSpace: false,
    });
    const nextModel = projectPrompt(result.prompt, result.mentions, getDisplayLabel);
    const projCaret = mapSourceCaretToProjected(result.sourceCaret, nextModel.spans);
    const caret = projectedToNormalizedOffset(nextModel.projected, projCaret);
    setTrigger(null); setMenu(null);
    commitSource(result.prompt, result.mentions, caret, `Inserted ${authored}.`);
  };

  const doUndo = () => {
    const h = historyRef.current!;
    if (h.index <= 0) return;
    h.index -= 1;
    const entry = h.entries[h.index]!;
    undoingRef.current = true;
    try {
      const nextModel = projectPrompt(entry.prompt, entry.mentions, getDisplayLabel);
      pendingCaretRef.current = normalizeTextareaText(nextModel.projected).length;
      setTrigger(null); setMenu(null);
      setAnnouncement("Undid prompt change.");
      onCommit(entry.prompt, entry.mentions);
      // Caret fixup runs in the layout effect after the value commits.
      // Do not steal focus or re-derive the trigger from stale spans here.
    } finally {
      undoingRef.current = false;
    }
  };

  const doRedo = () => {
    const h = historyRef.current!;
    if (h.index >= h.entries.length - 1) return;
    h.index += 1;
    const entry = h.entries[h.index]!;
    undoingRef.current = true;
    try {
      const redoModel = projectPrompt(entry.prompt, entry.mentions, getDisplayLabel);
      pendingCaretRef.current = normalizeTextareaText(redoModel.projected).length;
      setTrigger(null); setMenu(null);
      setAnnouncement("Redid prompt change.");
      onCommit(entry.prompt, entry.mentions);
      // Caret fixup runs in the layout effect after the value commits.
      // Do not steal focus or re-derive the trigger from stale spans here.
    } finally {
      undoingRef.current = false;
    }
  };

  const mentionQuery = trigger?.kind === "mention" ? trigger.query.toLowerCase() : "";
  const filteredTransfers = useMemo(() => {
    if (trigger?.kind !== "mention") return transferOptions;
    const needle = mentionQuery.trim();
    if (!needle) return transferOptions;
    return transferOptions.filter((option) =>
      option.label.toLowerCase().includes(needle) || option.ref.toLowerCase().includes(needle));
  }, [transferOptions, mentionQuery, trigger]);

  const filteredTools = useMemo(() => {
    if (trigger?.kind !== "mention") return toolOptions;
    return matchesTool(mentionQuery);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [toolOptions, mentionQuery, trigger]);

  const variableQuery = (trigger?.kind === "variable" ? trigger.query : "").toLowerCase();
  const filteredVariables = useMemo(() => {
    if (trigger?.kind !== "variable") return variableOptions;
    if (!variableQuery.trim()) return variableOptions;
    return variableOptions.filter((option) =>
      (option.expression ?? formatVariableReference(option.section, option.field)).toLowerCase().includes(variableQuery.trim().toLowerCase()));
  }, [variableOptions, variableQuery, trigger]);

  const groupedVariables = useMemo(() => {
    const groups = new Map<string, VariableOption[]>();
    for (const option of filteredVariables) {
      const list = groups.get(option.section) ?? [];
      list.push(option);
      groups.set(option.section, list);
    }
    return [...groups.entries()];
  }, [filteredVariables]);

  // Unified option model for one keyboard/pointer accessible listbox.
  // A typed "@" shows participants and enabled tools together; the toolbar
  // "@" and wrench buttons each show one kind.
  const unified = useMemo(() => {
    if (trigger?.kind === "mention") {
      return { kind: "mention" as const, transfers: filteredTransfers, tools: filteredTools, variables: [] as VariableOption[] };
    }
    if (trigger?.kind === "variable") {
      return { kind: "variable" as const, transfers: [] as TransferOption[], tools: [] as PromptToolOption[], variables: filteredVariables };
    }
    if (protectedMenu) {
      return menu === "variable"
        ? { kind: "variable" as const, transfers: [] as TransferOption[], tools: [] as PromptToolOption[], variables: [] as VariableOption[] }
        : menu === "tool"
          ? { kind: "tool" as const, transfers: [] as TransferOption[], tools: [] as PromptToolOption[], variables: [] as VariableOption[] }
          : { kind: "participant" as const, transfers: [] as TransferOption[], tools: [] as PromptToolOption[], variables: [] as VariableOption[] };
    }
    if (menu === "transfer") {
      return { kind: "participant" as const, transfers: transferOptions, tools: [] as PromptToolOption[], variables: [] as VariableOption[] };
    }
    if (menu === "tool") {
      return { kind: "tool" as const, transfers: [] as TransferOption[], tools: toolOptions, variables: [] as VariableOption[] };
    }
    if (menu === "variable") {
      return { kind: "variable" as const, transfers: [] as TransferOption[], tools: [] as PromptToolOption[], variables: variableOptions };
    }
    return null;
  }, [trigger, menu, protectedMenu, filteredTransfers, filteredTools, filteredVariables, transferOptions, toolOptions, variableOptions]);

  const suggestionCount = unified
    ? unified.kind === "mention"
      ? unified.transfers.length + unified.tools.length
      : unified.kind === "participant"
        ? unified.transfers.length
        : unified.kind === "tool"
          ? unified.tools.length
          : unified.variables.length
    : 0;

  const clampedIndex = suggestionCount > 0 ? clamp(activeIndex, 0, suggestionCount - 1) : 0;
  const activeOptionId = suggestionCount > 0 ? `${listboxId}-opt-${clampedIndex}` : undefined;

  /** Flattens the visible rows: transfers first, then tools, then variables. */
  const activeRow = (index: number): { kind: "transfer" | "tool" | "variable"; transfer?: TransferOption; tool?: PromptToolOption; variable?: VariableOption } | undefined => {
    if (!unified) return undefined;
    if (unified.kind === "mention") {
      if (index < unified.transfers.length) return { kind: "transfer", transfer: unified.transfers[index] };
      const tool = unified.tools[index - unified.transfers.length];
      return tool ? { kind: "tool", tool } : undefined;
    }
    if (unified.kind === "participant") {
      const transfer = unified.transfers[index];
      return transfer ? { kind: "transfer", transfer } : undefined;
    }
    if (unified.kind === "tool") {
      const tool = unified.tools[index];
      return tool ? { kind: "tool", tool } : undefined;
    }
    const variable = unified.variables[index];
    return variable ? { kind: "variable", variable } : undefined;
  };

  const listboxLabel = !unified
    ? "Prompt mentions"
    : unified.kind === "variable"
      ? "Call variables"
      : unified.kind === "tool"
        ? "Tools"
        : unified.kind === "participant"
          ? "Transfer destinations"
          : toolOptions.length > 0 ? "Participants and tools" : "Transfer destinations";

  const chooseActive = () => {
    const row = activeRow(clampedIndex);
    if (!row || suggestionCount === 0) return false;
    if (row.kind === "transfer" && row.transfer) { insertTransfer(row.transfer.ref, row.transfer.label); return true; }
    if (row.kind === "tool" && row.tool) { insertTool(row.tool.ref, row.tool.label, row.tool.target); return true; }
    if (row.kind === "variable" && row.variable) { insertVariable(row.variable); return true; }
    return false;
  };

  const staleMentions = useMemo(() => {
    const stale = new Map<string, PromptMention>();
    for (const segment of segments) {
      if (segment.mention && segment.resolved === false) {
        stale.set(`${segment.mention.start}:${segment.mention.end}:${segment.mention.text}`, segment.mention);
      }
    }
    return [...stale.values()];
  }, [segments]);

  const staleKindLabel = (mention: PromptMention) =>
    mention.kind === "participant" ? "transfer destination" : mention.kind === "tool" ? "tool" : "variable";

  const mentionCountLabel = !unified
    ? ""
    : unified.kind === "variable"
      ? "variables"
      : unified.kind === "tool"
        ? "tools"
        : unified.kind === "mention"
          ? "participants and tools"
          : "destinations";

  // Native beforeinput captures browser deletions that React's synthetic
  // onBeforeInput skips. Post-input selection anchors the fallback path.
  // A native input listener handles same-display replacements (e.g. paste of
  // identical "@Desk" over a bound "@Desk"): the DOM string is unchanged so
  // React suppresses onChange, but the binding must detach. Clearing the
  // pending edit there also avoids a duplicate commit if React redelivers.
  useEffect(() => {
    const area = textareaRef.current;
    if (!area || readOnly) return;
    function rememberEdit(event: InputEvent) {
      if (event.inputType === "historyUndo" || event.inputType === "historyRedo") {
        event.preventDefault();
        if (event.inputType === "historyUndo") doUndo();
        else doRedo();
        return;
      }
      pendingEditRef.current = {
        before: area!.value, preStart: area!.selectionStart, preEnd: area!.selectionEnd,
        inputType: event.inputType, data: event.data,
      };
    }
    function handleSameDisplayInput(event: Event) {
      if (compositionRange.current) return;
      const inputEvent = event as InputEvent;
      if (inputEvent.inputType === "historyUndo" || inputEvent.inputType === "historyRedo") return;
      const pending = pendingEditRef.current;
      if (!pending) return;
      if (area!.value !== textareaValue) return;
      if (pending.before !== textareaValue) {
        pendingEditRef.current = null;
        return;
      }
      const a = Math.min(pending.preStart, pending.preEnd);
      const b = Math.max(pending.preStart, pending.preEnd);
      if (a === b) {
        pendingEditRef.current = null;
        return;
      }
      const touches = textareaSpans.some((s) => s.projectedStart < b && s.projectedEnd > a);
      if (!touches) {
        pendingEditRef.current = null;
        return;
      }
      const preStartProj = normalizedToProjectedOffset(projected, pending.preStart);
      const preEndProj = normalizedToProjectedOffset(projected, pending.preEnd);
      const result = applyProjectedEdit({
        sourceBefore: value,
        mentionsBefore: mentions,
        spansBefore: spans,
        projectedBefore: projected,
        preStart: preStartProj,
        preEnd: preEndProj,
        inputType: pending.inputType,
        projectedAfter: projected,
        isReadable,
      });
      pendingEditRef.current = null;
      if (result.prompt === value && mentionsEqual(result.mentions, mentions)) return;
      const nextModel = projectPrompt(result.prompt, result.mentions, getDisplayLabel);
      const projCaret = mapSourceCaretToProjected(result.sourceCaret, nextModel.spans);
      const normCaret = projectedToNormalizedOffset(nextModel.projected, projCaret);
      commitSource(result.prompt, result.mentions, normCaret);
    }
    area.addEventListener("beforeinput", rememberEdit);
    area.addEventListener("input", handleSameDisplayInput);
    return () => {
      area.removeEventListener("beforeinput", rememberEdit);
      area.removeEventListener("input", handleSameDisplayInput);
    };
  });

  function editTextarea(nextNormalized: string, postCaretNorm: number) {
    const pending = pendingEditRef.current;
    pendingEditRef.current = null;
    // The next actual edit clears an Escape/pointer dismiss suppression so
    // typing can reopen the picker.
    suppressRef.current = null;
    setCaretPos(postCaretNorm);
    if (nextNormalized === textareaValue && !pending) return;
    let preStartNorm = pending?.preStart ?? 0;
    let preEndNorm = pending?.preEnd ?? 0;
    let inputType = pending?.inputType ?? "";
    if (!pending || pending.before !== textareaValue) {
      // Autofill and programmatic replacements can skip beforeinput.
      // Anchor the unchanged suffix at the browser's resulting caret.
      let suffix = 0;
      while (suffix < nextNormalized.length - postCaretNorm && suffix < textareaValue.length &&
             textareaValue[textareaValue.length - suffix - 1] === nextNormalized[nextNormalized.length - suffix - 1]) suffix++;
      preEndNorm = textareaValue.length - suffix;
      preStartNorm = 0;
      while (preStartNorm < Math.min(preEndNorm, postCaretNorm) && textareaValue[preStartNorm] === nextNormalized[preStartNorm]) preStartNorm++;
      inputType = "insertReplacementText";
    }
    const result = applyTextareaEdit({
      sourceBefore: value, mentionsBefore: mentions, spansBefore: spans,
      projectedBefore: projected, normalizedBefore: textareaValue,
      preStartNorm, preEndNorm, inputType, normalizedAfter: nextNormalized, isReadable,
      getDisplayLabel,
    });
    commitSource(result.prompt, result.mentions, result.normalizedCaret);
    refreshTrigger(nextNormalized, postCaretNorm);
  }

  const copySelectionAsAuthored = (event: React.ClipboardEvent<HTMLTextAreaElement>) => {
    const area = event.currentTarget;
    const start = area.selectionStart ?? 0;
    const end = area.selectionEnd ?? 0;
    if (end <= start) return;
    // Bound chips copy as their authored Markdown (`@participant:p5`,
    // `@tool:transfer`, `{{case.status}}`); a partial edge selection still
    // copies the full token so the chip pastes back intact as source.
    const text = selectedAuthoredText(textareaValue, textareaSpans, start, end);
    if (!text) return;
    event.preventDefault();
    event.clipboardData.setData("text/plain", text);
  };

  const cutSelectionAsAuthored = (event: React.ClipboardEvent<HTMLTextAreaElement>) => {
    const area = event.currentTarget;
    const start = area.selectionStart ?? 0;
    const end = area.selectionEnd ?? 0;
    if (end <= start) return;
    copySelectionAsAuthored(event);
    if (event.defaultPrevented) {
      // Route the deletion through the transaction path so overlapped
      // bindings detach atomically instead of leaving half chips.
      pendingEditRef.current = { before: textareaValue, preStart: start, preEnd: end, inputType: "deleteContentBackward", data: null };
      editTextarea(textareaValue.slice(0, start) + textareaValue.slice(end), start);
    }
  };

  const pickerOpen = Boolean(unified) && !readOnly;
  // Accessible context for the native textarea: the aria-hidden mirror and
  // one-time insert announcement cannot distinguish a participant from a
  // tool once reopened, so describe the bound chip at the caret.
  const boundAtCaret = useMemo(() => {
    if (caretPos === null) return undefined;
    return textareaSpans.find((span) => caretPos >= span.projectedStart && caretPos <= span.projectedEnd);
  }, [textareaSpans, caretPos]);
  const boundDescription = useMemo(() => {
    if (!boundAtCaret) return "";
    const kindLabel =
      boundAtCaret.mention.kind === "participant" ? "Participant"
        : boundAtCaret.mention.kind === "tool" ? "Tool"
          : "Variable";
    return `${kindLabel} ${boundAtCaret.display}`;
  }, [boundAtCaret]);
  const describedByIds = [describedBy, boundId].filter(Boolean).join(" ") || undefined;
  // Resolve the portal host outside render: reading textareaRef.current during
  // render breaks refs rules and can pin the listbox to a stale dialog.
  useLayoutEffect(() => {
    if (!pickerOpen) return;
    setPickerPortalTarget(resolvePickerPortalTarget(textareaRef.current));
  }, [pickerOpen]);
  useEffect(() => {
    if (!pickerOpen) return;
    function dismissOutside(event: Event) {
      if (!(event.target instanceof Node)) return;
      if (editorRef.current?.contains(event.target) || listRef.current?.contains(event.target)) return;
      const area = textareaRef.current;
      // Pointer/focus dismiss also suppresses the synthetic reopen until the
      // next edit or caret movement, matching the Escape path.
      if (area) suppressRef.current = { value: area.value, caret: area.selectionStart ?? area.value.length };
      setMenu(null);
      setTrigger(null);
    }
    document.addEventListener("focusin", dismissOutside);
    document.addEventListener("pointerdown", dismissOutside, true);
    return () => {
      document.removeEventListener("focusin", dismissOutside);
      document.removeEventListener("pointerdown", dismissOutside, true);
    };
  }, [pickerOpen]);

  useLayoutEffect(() => {
    if (!pickerOpen) return;
    measureAnchor();
    window.addEventListener("scroll", measureAnchor, true);
    window.addEventListener("resize", measureAnchor);
    return () => {
      window.removeEventListener("scroll", measureAnchor, true);
      window.removeEventListener("resize", measureAnchor);
    };
  }, [pickerOpen, pickerPortalTarget, trigger, menu, suggestionCount, projected]);

  // Keep textarea focus and scroll only the listbox to reveal the active
  // option in long results.
  useEffect(() => {
    if (!pickerOpen) return;
    const option = document.getElementById(`${listboxId}-opt-${clampedIndex}`);
    (option as HTMLElement | null)?.scrollIntoView?.({ block: "nearest" });
  }, [pickerOpen, listboxId, clampedIndex]);

  return (
    <div ref={editorRef} className="space-y-2">
      <div className="relative flex items-center justify-between gap-2">
        <div className="flex items-center gap-1">
          <label htmlFor={inputId} className="wrap-anywhere text-sm leading-snug font-medium">{label}</label>
          {liquidBriefing && <TooltipProvider><Tooltip open={briefingHintOpen} onOpenChange={setBriefingHintOpen}>
            <TooltipTrigger asChild>
              <Button type="button" variant="ghost" size="icon-sm" className="size-6 text-muted-foreground"
                aria-label="About private briefing"
                onClick={event => { event.preventDefault(); setBriefingHintOpen(true); }}>
                <Info className="size-3.5" aria-hidden="true" />
              </Button>
            </TooltipTrigger>
            <TooltipContent side="top" align="start" sideOffset={4} collisionPadding={12} className="max-w-64 leading-relaxed">
              Spoken privately to this person before they join the caller.
            </TooltipContent>
          </Tooltip></TooltipProvider>}
        </div>
        <div className="absolute right-0 flex items-center gap-1" role="group" aria-label="Insert mention">
          {!liquidBriefing && <><button type="button" className="inline-flex size-6 items-center justify-center rounded hover:bg-control-hover" aria-label="Insert transfer mention"
            aria-haspopup="listbox" aria-expanded={pickerOpen && (unified?.kind === "participant" || unified?.kind === "mention")} disabled={readOnly}
            onMouseDown={(event) => { event.preventDefault(); }}
            onClick={() => {
              if (readOnly) return;
              const area = textareaRef.current;
              if (area) {
                lastSelRef.current = { start: area.selectionStart ?? textareaValue.length, end: area.selectionEnd ?? textareaValue.length };
              }
              setProtectedMenu(selectionIsProtected(area?.selectionStart ?? textareaValue.length, area?.selectionEnd ?? textareaValue.length));
              setMenu(menu === "transfer" ? null : "transfer"); setTrigger(null); setActiveIndex(0);
              measureAnchor();
              textareaRef.current?.focus();
            }}>
            <AtSign className="h-4 w-4" aria-hidden="true" />
          </button>
          <button type="button" className="inline-flex size-6 items-center justify-center rounded hover:bg-control-hover" aria-label="Insert tool mention"
            aria-haspopup="listbox" aria-expanded={pickerOpen && (unified?.kind === "tool" || unified?.kind === "mention")} disabled={readOnly}
            onMouseDown={(event) => { event.preventDefault(); }}
            onClick={() => {
              if (readOnly) return;
              const area = textareaRef.current;
              if (area) {
                lastSelRef.current = { start: area.selectionStart ?? textareaValue.length, end: area.selectionEnd ?? textareaValue.length };
              }
              setProtectedMenu(selectionIsProtected(area?.selectionStart ?? textareaValue.length, area?.selectionEnd ?? textareaValue.length));
              setMenu(menu === "tool" ? null : "tool"); setTrigger(null); setActiveIndex(0);
              measureAnchor();
              textareaRef.current?.focus();
            }}>
            <Wrench className="h-4 w-4" aria-hidden="true" />
          </button></>}
          <button type="button" className="inline-flex size-6 items-center justify-center rounded hover:bg-control-hover" aria-label="Insert variable"
            aria-haspopup="listbox" aria-expanded={pickerOpen && unified?.kind === "variable"} disabled={readOnly}
            onMouseDown={(event) => { event.preventDefault(); }}
            onClick={() => {
              if (readOnly) return;
              const area = textareaRef.current;
              if (area) {
                lastSelRef.current = { start: area.selectionStart ?? textareaValue.length, end: area.selectionEnd ?? textareaValue.length };
              }
              setProtectedMenu(selectionIsProtected(area?.selectionStart ?? textareaValue.length, area?.selectionEnd ?? textareaValue.length));
              setMenu(menu === "variable" ? null : "variable"); setTrigger(null); setActiveIndex(0);
              measureAnchor();
              textareaRef.current?.focus();
            }}>
            <Braces className="h-4 w-4" aria-hidden="true" />
          </button>
        </div>
      </div>
      <div className="relative rounded-md dark:bg-input/30">
        <div ref={highlightRef} aria-hidden="true"
          className="pointer-events-none absolute inset-0 overflow-hidden rounded-md border border-transparent bg-transparent px-3 py-2 text-base whitespace-pre-wrap break-words md:text-sm">
          {compositionText ?? segments.map((segment) => {
            const mention = segment.mention;
            if (!mention) return <span key={segment.key}>{segment.text}</span>;
            const binding = segment.resolved ? mention.kind : "unresolved";
            const display = segment.display ?? "";
            // The native "@" glyph is a fixed-width icon slot: the mirror keeps
            // the exact display text (so caret measurement matches the
            // textarea) while the icon paints over the transparent "@" with
            // zero layout width. Screen readers use the picker rows, live
            // announcements and stale repair text instead of this mirror.
            const icon = mention.kind === "tool"
              ? <Wrench className="prompt-chip-glyph" aria-hidden="true" />
              : mention.kind === "participant"
                ? transferOptions.find((option) => option.ref === mention.participant_ref)?.kind === "agent"
                  ? <Bot className="prompt-chip-glyph" aria-hidden="true" />
                  : <User className="prompt-chip-glyph" aria-hidden="true" />
                : null;
            if (!icon || !display.startsWith("@")) {
              return <span key={segment.key} className="prompt-binding" data-binding={binding}>{display}</span>;
            }
            return (
              <span key={segment.key} className="prompt-binding" data-binding={binding}>
                <span className="prompt-chip-slot"><span className="opacity-0">@</span>{icon}</span>
                <span>{display.slice(1)}</span>
              </span>
            );
          })}
          {textareaValue.endsWith("\n") ? "\n" : ""}
        </div>
        <textarea ref={textareaRef} id={inputId} rows={liquidBriefing ? 4 : 10} value={compositionText ?? textareaValue} disabled={readOnly} aria-label={label}
          data-issue-control aria-invalid={invalid} aria-describedby={describedByIds} spellCheck={false}
          aria-controls={pickerOpen ? listboxId : undefined} aria-expanded={pickerOpen}
          aria-activedescendant={activeOptionId} aria-autocomplete="list"
          className="field-sizing-fixed prompt-field relative block min-h-16 w-full rounded-md border border-input bg-transparent px-3 py-2 text-base text-transparent caret-foreground shadow-xs transition-[color,box-shadow] outline-none placeholder:text-muted-foreground focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/50 disabled:cursor-not-allowed disabled:opacity-50 md:text-sm"
          onScroll={syncScroll}
          onCopy={copySelectionAsAuthored}
          onCut={cutSelectionAsAuthored}
          onChange={(event) => {
            const field = event.currentTarget;
            if (compositionRange.current) setCompositionText(field.value);
            else editTextarea(field.value, field.selectionStart);
          }}
          onFocus={(event) => {
            const caret = event.currentTarget.selectionStart ?? event.currentTarget.value.length;
            setCaretPos(caret);
            if (!menu) refreshTrigger(event.currentTarget.value, caret);
          }}
          onSelect={(event) => {
            const el = event.currentTarget;
            const caret = el.selectionStart ?? el.value.length;
            lastSelRef.current = { start: el.selectionStart ?? 0, end: el.selectionEnd ?? 0 };
            setCaretPos(caret);
            refreshTrigger(el.value, caret);
            measureAnchor();
            syncScroll();
          }}
          onKeyDown={(event) => {
            const native = event.nativeEvent as KeyboardEvent;
            const isComposing = native.isComposing || event.key === "Process";
            // Never swallow an IME Escape: let the input method cancel its own composition.
            if (isComposing) return;
            if ((event.ctrlKey || event.metaKey) && !event.altKey) {
              const key = event.key.toLowerCase();
              if (key === "z" && !event.shiftKey) { event.preventDefault(); doUndo(); return; }
              if ((key === "y") || (key === "z" && event.shiftKey)) { event.preventDefault(); doRedo(); return; }
            }
            if (event.key === "Tab" && unified) {
              // Keyboard-only flow: close without trapping focus; focusin
              // dismissal also fires as focus leaves.
              const area = event.currentTarget;
              suppressRef.current = { value: area.value, caret: area.selectionStart ?? area.value.length };
              setTrigger(null); setMenu(null);
              return;
            }
            if (!unified) {
              if (event.key === "Escape" && menu) {
                const area = event.currentTarget;
                suppressRef.current = { value: area.value, caret: area.selectionStart ?? area.value.length };
                event.preventDefault(); setMenu(null);
              }
              return;
            }
            if (event.key === "Escape") {
              const area = event.currentTarget;
              suppressRef.current = { value: area.value, caret: area.selectionStart ?? area.value.length };
              event.preventDefault(); setTrigger(null); setMenu(null); return;
            }
            if (event.key === "ArrowDown" || event.key === "ArrowUp") {
              if (suggestionCount === 0) return;
              event.preventDefault();
              // Arrow movement is an explicit caret intent: allow the picker
              // to stay open even after a prior dismiss suppression.
              suppressRef.current = null;
              setActiveIndex((index) => {
                const size = suggestionCount || 1;
                const base = clamp(index, 0, size - 1);
                return event.key === "ArrowDown" ? (base + 1) % size : (base - 1 + size) % size;
              });
              return;
            }
            if (event.key === "Enter" && !event.shiftKey) {
              if (suggestionCount === 0) return;
              event.preventDefault();
              chooseActive();
            }
          }}
          onCompositionStart={(event) => {
            const area = event.currentTarget;
            compositionRange.current = { start: area.selectionStart, end: area.selectionEnd };
            setCompositionText(area.value);
            setTrigger(null);
            setMenu(null);
          }}
          onCompositionEnd={(event) => {
            const area = event.currentTarget;
            const initial = compositionRange.current;
            compositionRange.current = null;
            setCompositionText(null);
            if (initial) {
              pendingEditRef.current = { before: textareaValue, preStart: initial.start, preEnd: initial.end,
                inputType: "insertCompositionText", data: event.data };
              editTextarea(area.value, area.selectionStart);
            }
          }}
        />
        {pickerOpen && unified && pickerPortalTarget && createPortal(
          <div id={listboxId} ref={listRef} className="fixed z-50 w-64 max-w-[calc(100vw-12px)] overflow-auto rounded-md border bg-popover text-popover-foreground shadow-md"
            role="listbox"
            aria-label={listboxLabel}>
            <span id={`${listboxId}-kind-participant`} className="sr-only">Participant</span>
            <span id={`${listboxId}-kind-tool`} className="sr-only">Tool</span>
            <span id={`${listboxId}-kind-variable`} className="sr-only">Variable</span>
            {suggestionCount === 0
              ? <p className="p-3 text-xs text-muted-foreground">{menu && protectedMenu
                ? "Mentions are not available inside code."
                : unified.kind === "variable"
                  ? "No readable variables match."
                  : unified.kind === "tool"
                    ? "No enabled tools match."
                    : unified.kind === "mention"
                      ? "No participants or tools match."
                      : "No transfer destinations match. Add destinations in the Transfers tab."}</p>
              : unified.kind === "variable"
                ? groupedVariables.flatMap(([section, options]) => [
                  <p key={`h-${section}`} className="px-3 pt-2 text-[11px] font-medium tracking-wide text-muted-foreground uppercase">{section}</p>,
                  ...options.map((option) => {
                    const flat = unified.variables.indexOf(option);
                    return (
                      <button key={`${option.section}.${option.field}`} id={`${listboxId}-opt-${flat}`} type="button" tabIndex={-1} role="option" aria-selected={flat === clampedIndex}
                        aria-describedby={`${listboxId}-kind-variable`}
                        className={`flex w-full items-center justify-between px-3 py-2 text-left text-sm hover:bg-accent ${flat === clampedIndex ? "bg-accent" : ""}`}
                        onMouseDown={(event) => { event.preventDefault(); insertVariable(option); }}
                        onClick={() => insertVariable(option)}>
                        <span>{option.expression ?? formatVariableReference(option.section, option.field)}</span>
                      </button>);
                  }),
                ])
                : <MentionRows
                  listboxId={listboxId}
                  clampedIndex={clampedIndex}
                  transfers={unified.kind === "tool" ? [] : unified.transfers}
                  tools={unified.kind === "participant" ? [] : unified.tools}
                  transferOffset={0}
                  onTransfer={insertTransfer}
                  onTool={insertTool}
                />}
          </div>, pickerPortalTarget
        )}
      </div>
      <p id={boundId} className="sr-only">{boundDescription}</p>
      {staleMentions.length > 0 && !readOnly && (
        <ul className="space-y-1">
          {staleMentions.map((stale) => {
            const currentOption =
              stale.kind === "tool" ? toolOptionByRef.get(stale.tool_ref) : undefined;
            return (
              <li key={`${stale.start}:${stale.end}:${stale.text}`} className="flex flex-wrap items-center gap-2 text-xs">
                <span className="text-muted-foreground">Unavailable {staleKindLabel(stale)} “{stale.text}”</span>
                {currentOption ? (
                  <button type="button" className="underline underline-offset-2 hover:text-foreground"
                    onClick={() => {
                      // Selection-only repair for a reused alias: keep the
                      // same authored token but adopt the current target so
                      // the chip resolves again. Deliberate unbinding stays
                      // available via Keep as plain text and is never
                      // overwritten on click-away.
                      const repaired = mentions.map((mention) =>
                        mention.start === stale.start && mention.end === stale.end && mention.text === stale.text && mention.kind === "tool"
                          ? { ...mention, tool_ref: currentOption.ref, target: { ...currentOption.target } }
                          : mention,
                      );
                      commitSource(value, repaired, null, `Updated ${stale.text} to ${currentOption.label}.`);
                    }}>
                    Update to {currentOption.label}
                  </button>
                ) : null}
                <button type="button" className="underline underline-offset-2 hover:text-foreground"
                  onClick={() => {
                    const next = detachMention(value, mentions, stale);
                    commitSource(next.prompt, next.mentions, null, `Kept ${stale.text} as plain text.`);
                  }}>
                  Keep as plain text
                </button>
              </li>
            );
          })}
        </ul>
      )}
      <div aria-live="polite" className="sr-only">{announcement}{trigger ? ` ${suggestionCount} ${mentionCountLabel} available.` : ""}</div>
    </div>
  );
}
