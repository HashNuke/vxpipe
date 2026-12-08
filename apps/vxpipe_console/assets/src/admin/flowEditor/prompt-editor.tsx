import { createPortal } from "react-dom";
import { useLayoutEffect, useEffect, useMemo, useRef, useState } from "react";
import { AtSign, Braces } from "lucide-react";
import {
  findLiteralRanges,
  findVariableTrigger,
  formatVariableReference,
  isEscaped,
  type Trigger,
} from "./prompt-mentions";
import { parseMarkdown, type MarkdownDoc } from "./prompt-markdown";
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
  type ProjectedModel,
} from "./prompt-editor-transactions";
import type { PromptMention } from "./types";

export type TransferOption = { ref: string; label: string };
export type VariableOption = { section: string; field: string };

type Props = {
  value: string;
  mentions: PromptMention[];
  readOnly: boolean;
  onCommit: (prompt: string, mentions: PromptMention[]) => void;
  transferOptions: TransferOption[];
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

const EMAIL_LOCAL = /[A-Za-z0-9._%+-]/;

/**
 * Participant trigger that tolerates spaces so names like "Billing desk"
 * keep the picker open while typing, including IME composition.
 */
function findParticipantTriggerInclusive(prompt: string, caret: number, doc?: MarkdownDoc): Trigger | undefined {
  const clamped = Math.max(0, Math.min(caret, prompt.length));
  const at = prompt.lastIndexOf("@", clamped - 1);
  if (at < 0 || clamped - at > 1 + 128) return undefined;
  if (isEscaped(prompt, at)) return undefined;
  if (at > 0 && EMAIL_LOCAL.test(prompt[at - 1]!)) return undefined;
  const query = prompt.slice(at + 1, clamped);
  if (query.includes("@") || query.includes("\n")) return undefined;
  const ranges = doc ? doc.ranges : findLiteralRanges(prompt);
  if (ranges.some((range) => at >= range.start && at < range.end)) return undefined;
  return { start: at, query };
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

export function PromptEditor({ value, mentions, readOnly, onCommit, transferOptions, variableOptions, getDisplayLabel, id, invalid, describedBy }: Props) {
  const textareaRef = useRef<HTMLTextAreaElement>(null);
  const highlightRef = useRef<HTMLDivElement>(null);
  const editorRef = useRef<HTMLDivElement>(null);
  const listRef = useRef<HTMLDivElement>(null);
  const [menu, setMenu] = useState<null | "transfer" | "variable">(null);
  const [trigger, setTrigger] = useState<(Trigger & { kind: "participant" | "variable" }) | null>(null);
  const [activeIndex, setActiveIndex] = useState(0);
  const [announcement, setAnnouncement] = useState("");
  const [pickerPortalTarget, setPickerPortalTarget] = useState<HTMLElement | null>(null);

  const inputId = id ?? "prompt-editor";
  const listboxId = `${inputId}-listbox`;
  const isReadable = useMemo(() => isReadableFactory(variableOptions), [variableOptions]);
  const allowedRefs = useMemo(() => new Set(transferOptions.map((option) => option.ref)), [transferOptions]);

  const compositionRange = useRef<{ start: number; end: number } | null>(null);
  const [compositionText, setCompositionText] = useState<string | null>(null);
  const [protectedMenu, setProtectedMenu] = useState(false);
  const pendingEditRef = useRef<{ before: string; preStart: number; preEnd: number; inputType: string; data: string | null } | null>(null);
  const lastSelRef = useRef<{ start: number; end: number } | null>(null);
  const pendingCaretRef = useRef<number | null>(null);
  const undoingRef = useRef(false);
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
          : isReadable(stored.section, stored.field);
      parts.push({ text: span.display, key: `m-${span.projectedStart}`, mention: stored, display: span.display, resolved });
      cursor = span.projectedEnd;
    }
    if (cursor < textareaValue.length) parts.push({ text: textareaValue.slice(cursor), key: `t-${cursor}` });
    if (!parts.length) parts.push({ text: "", key: "empty" });
    return parts;
  }, [textareaValue, textareaSpans, allowedRefs, isReadable]);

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

  const matchesTransfer = (query: string) => {
    const needle = query.trim().toLowerCase();
    if (!needle) return transferOptions;
    return transferOptions.filter((option) =>
      option.label.toLowerCase().includes(needle) || option.ref.toLowerCase().includes(needle));
  };

  const refreshTrigger = (text: string, caret: number) => {
    if (readOnly || compositionRange.current) { setTrigger(null); return; }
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
    const participant = findParticipantTriggerInclusive(text, caret, doc);
    if (participant) {
      // Already-bound "@Label" must not reopen the picker.
      if (isInsideSpan(textareaSpans, participant.start)) { setTrigger(null); return; }
      if (textareaSpans.some((s) => caret > s.projectedStart && caret < s.projectedEnd)) { setTrigger(null); return; }
      const candidates = matchesTransfer(participant.query);
      // Arbitrary prose with whitespace and no candidate stays closed.
      if (candidates.length === 0 && /\s/.test(participant.query)) { setTrigger(null); return; }
      setTrigger({ ...participant, kind: "participant" });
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
    const sel = currentProjectedSelection();
    if (selectionIsProtected(sel.start, sel.end)) {
      setAnnouncement("Mentions are not available inside code.");
      return;
    }
    const activeTrigger: Trigger | null = trigger?.kind === "participant" ? trigger : null;
    // When the picker was opened from the toolbar there is no "@" trigger;
    // insert purely at the current selection so the next character survives.
    const start = activeTrigger ? activeTrigger.start : sel.start;
    const end = activeTrigger ? activeTrigger.start + 1 + activeTrigger.query.length : sel.end;
    const startProj = normalizedToProjectedOffset(projected, start);
    const endProj = normalizedToProjectedOffset(projected, end);
    const result = insertMentionAtProjectedSelection({
      sourceBefore: value,
      mentionsBefore: mentions,
      spansBefore: spans,
      selStart: startProj,
      selEnd: endProj,
      authored: `@${label}`,
      mention: { kind: "participant", participant_ref: ref, text: `@${label}` },
      trailingSpace: true,
    });
    const nextModel = projectPrompt(result.prompt, result.mentions, getDisplayLabel);
    const projCaret = mapSourceCaretToProjected(result.sourceCaret, nextModel.spans);
    const caret = projectedToNormalizedOffset(nextModel.projected, projCaret);
    setTrigger(null); setMenu(null);
    commitSource(result.prompt, result.mentions, caret, `Inserted ${label}.`);
  };

  const insertVariable = (section: string, field: string) => {
    if (readOnly) return;
    const sel = currentProjectedSelection();
    if (selectionIsProtected(sel.start, sel.end)) {
      setAnnouncement("Mentions are not available inside code.");
      return;
    }
    const activeTrigger: Trigger | null = trigger?.kind === "variable" ? trigger : null;
    const start = activeTrigger ? activeTrigger.start : sel.start;
    const end = activeTrigger ? activeTrigger.start + 2 + activeTrigger.query.length : sel.end;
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

  const participantQuery = trigger?.kind === "participant" ? trigger.query.toLowerCase() : "";
  const filteredTransfers = useMemo(() => {
    if (trigger?.kind !== "participant") return transferOptions;
    const needle = participantQuery.trim();
    if (!needle) return transferOptions;
    return transferOptions.filter((option) =>
      option.label.toLowerCase().includes(needle) || option.ref.toLowerCase().includes(needle));
  }, [transferOptions, participantQuery, trigger]);

  const variableQuery = (trigger?.kind === "variable" ? trigger.query : "").toLowerCase();
  const filteredVariables = useMemo(() => {
    if (trigger?.kind !== "variable") return variableOptions;
    if (!variableQuery.trim()) return variableOptions;
    return variableOptions.filter((option) =>
      formatVariableReference(option.section, option.field).toLowerCase().includes(variableQuery.trim().toLowerCase()));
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
  const unified = useMemo(() => {
    if (trigger?.kind === "participant") {
      return { kind: "participant" as const, transfers: filteredTransfers, variables: [] as VariableOption[] };
    }
    if (trigger?.kind === "variable") {
      return { kind: "variable" as const, transfers: [] as TransferOption[], variables: filteredVariables };
    }
    if (protectedMenu) {
      return menu === "variable"
        ? { kind: "variable" as const, transfers: [] as TransferOption[], variables: [] as VariableOption[] }
        : { kind: "participant" as const, transfers: [] as TransferOption[], variables: [] as VariableOption[] };
    }
    if (menu === "transfer") {
      return { kind: "participant" as const, transfers: transferOptions, variables: [] as VariableOption[] };
    }
    if (menu === "variable") {
      return { kind: "variable" as const, transfers: [] as TransferOption[], variables: variableOptions };
    }
    return null;
  }, [trigger, menu, protectedMenu, filteredTransfers, filteredVariables, transferOptions, variableOptions]);

  const suggestionCount = unified
    ? unified.kind === "participant"
      ? unified.transfers.length
      : unified.variables.length
    : 0;

  const clampedIndex = suggestionCount > 0 ? clamp(activeIndex, 0, suggestionCount - 1) : 0;
  const activeOptionId = suggestionCount > 0 ? `${listboxId}-opt-${clampedIndex}` : undefined;

  const chooseActive = () => {
    if (!unified || suggestionCount === 0) return false;
    if (unified.kind === "participant") {
      const choice = unified.transfers[clampedIndex];
      if (choice) { insertTransfer(choice.ref, choice.label); return true; }
    } else {
      const choice = unified.variables[clampedIndex];
      if (choice) { insertVariable(choice.section, choice.field); return true; }
    }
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

  const pickerOpen = Boolean(unified) && !readOnly;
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

  return (
    <div ref={editorRef} className="space-y-2">
      <div className="relative flex items-center justify-between gap-2">
        <label htmlFor={inputId} className="wrap-anywhere text-sm leading-snug font-medium">Prompt</label>
        <div className="absolute right-0 flex items-center gap-1" role="group" aria-label="Insert mention">
          <button type="button" className="inline-flex size-6 items-center justify-center rounded hover:bg-control-hover" aria-label="Insert transfer mention"
            aria-haspopup="listbox" aria-expanded={pickerOpen && unified?.kind === "participant"} disabled={readOnly}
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
      <div className="relative">
        <div ref={highlightRef} aria-hidden="true"
          className="pointer-events-none absolute inset-0 overflow-hidden rounded-md border border-transparent bg-transparent px-3 py-2 text-base whitespace-pre-wrap break-words md:text-sm">
          {compositionText ?? segments.map((segment) => segment.mention
            ? <span key={segment.key} className={segment.resolved
              ? "rounded bg-primary/15"
              : "rounded bg-destructive/10 text-destructive underline decoration-dotted"}>{segment.display}</span>
            : <span key={segment.key}>{segment.text}</span>)}
          {textareaValue.endsWith("\n") ? "\n" : ""}
        </div>
        <textarea ref={textareaRef} id={inputId} rows={10} value={compositionText ?? textareaValue} disabled={readOnly} aria-label="Prompt"
          data-issue-control aria-invalid={invalid} aria-describedby={describedBy} spellCheck={false}
          aria-controls={pickerOpen ? listboxId : undefined} aria-expanded={pickerOpen}
          aria-activedescendant={activeOptionId} aria-autocomplete="list"
          className="field-sizing-fixed relative block min-h-16 w-full rounded-md border border-input bg-transparent px-3 py-2 text-base text-transparent caret-foreground shadow-xs transition-[color,box-shadow] outline-none placeholder:text-muted-foreground focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/50 disabled:cursor-not-allowed disabled:opacity-50 md:text-sm dark:bg-input/30"
          onScroll={syncScroll}
          onChange={(event) => {
            const field = event.currentTarget;
            if (compositionRange.current) setCompositionText(field.value);
            else editTextarea(field.value, field.selectionStart);
          }}
          onFocus={(event) => {
            if (!menu) refreshTrigger(event.currentTarget.value, event.currentTarget.selectionStart);
          }}
          onSelect={(event) => {
            const el = event.currentTarget;
            lastSelRef.current = { start: el.selectionStart ?? 0, end: el.selectionEnd ?? 0 };
            refreshTrigger(el.value, el.selectionStart ?? el.value.length);
            measureAnchor();
            syncScroll();
          }}
          onKeyDown={(event) => {
            const native = event.nativeEvent as KeyboardEvent;
            const isComposing = native.isComposing || event.key === "Process";
            if ((event.ctrlKey || event.metaKey) && !event.altKey) {
              const key = event.key.toLowerCase();
              if (key === "z" && !event.shiftKey) { event.preventDefault(); doUndo(); return; }
              if ((key === "y") || (key === "z" && event.shiftKey)) { event.preventDefault(); doRedo(); return; }
            }
            if (!unified) {
              if (event.key === "Escape" && menu) { event.preventDefault(); setMenu(null); }
              return;
            }
            if (event.key === "Escape") { event.preventDefault(); setTrigger(null); setMenu(null); return; }
            if (isComposing) return;
            if (event.key === "ArrowDown" || event.key === "ArrowUp") {
              if (suggestionCount === 0) return;
              event.preventDefault();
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
            aria-label={unified.kind === "participant" ? "Transfer destinations" : "Call variables"}>
            {suggestionCount === 0
              ? <p className="p-3 text-xs text-muted-foreground">{menu && protectedMenu
                ? "Mentions are not available inside code."
                : unified.kind === "participant"
                  ? "No transfer destinations match. Add destinations in the Transfers tab."
                  : "No readable variables match."}</p>
              : unified.kind === "participant"
                ? unified.transfers.map((option, index) => (
                  <button key={option.ref} id={`${listboxId}-opt-${index}`} type="button" tabIndex={-1} role="option" aria-selected={index === clampedIndex}
                    className={`flex w-full items-center justify-between px-3 py-2 text-left text-sm hover:bg-accent ${index === clampedIndex ? "bg-accent" : ""}`}
                    onMouseDown={(event) => { event.preventDefault(); insertTransfer(option.ref, option.label); }}
                    onClick={() => insertTransfer(option.ref, option.label)}>
                    <span>@{option.label}</span>
                  </button>))
                : groupedVariables.flatMap(([section, options]) => [
                  <p key={`h-${section}`} className="px-3 pt-2 text-[11px] font-medium tracking-wide text-muted-foreground uppercase">{section}</p>,
                  ...options.map((option) => {
                    const flat = unified.variables.indexOf(option);
                    return (
                      <button key={`${option.section}.${option.field}`} id={`${listboxId}-opt-${flat}`} type="button" tabIndex={-1} role="option" aria-selected={flat === clampedIndex}
                        className={`flex w-full items-center justify-between px-3 py-2 text-left text-sm hover:bg-accent ${flat === clampedIndex ? "bg-accent" : ""}`}
                        onMouseDown={(event) => { event.preventDefault(); insertVariable(option.section, option.field); }}
                        onClick={() => insertVariable(option.section, option.field)}>
                        <span>{formatVariableReference(option.section, option.field)}</span>
                      </button>);
                  }),
                ])}
          </div>, pickerPortalTarget
        )}
      </div>
      {staleMentions.length > 0 && !readOnly && (
        <ul className="space-y-1">
          {staleMentions.map((stale) => (
            <li key={`${stale.start}:${stale.end}:${stale.text}`} className="flex flex-wrap items-center gap-2 text-xs">
              <span className="text-muted-foreground">Unavailable {stale.kind === "participant" ? "transfer destination" : "variable"} “{stale.text}”</span>
              <button type="button" className="underline underline-offset-2 hover:text-foreground"
                onClick={() => {
                  const next = detachMention(value, mentions, stale);
                  commitSource(next.prompt, next.mentions, null, `Kept ${stale.text} as plain text.`);
                }}>
                Keep as plain text
              </button>
            </li>
          ))}
        </ul>
      )}
      <div aria-live="polite" className="sr-only">{announcement}{trigger ? ` ${suggestionCount} ${trigger.kind === "participant" ? "destinations" : "variables"} available.` : ""}</div>
    </div>
  );
}
