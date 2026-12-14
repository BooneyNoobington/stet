import { type EditorState, type Extension, type Range, StateEffect, StateField } from "@codemirror/state";
import {
  Decoration,
  type DecorationSet,
  EditorView,
  hoverTooltip,
  ViewPlugin,
  type ViewUpdate,
} from "@codemirror/view";
import { settingsField } from "./settings";

/**
 * Wiki names in the prose: a quiet dotted underline, a card with the entry's quick facts on
 * hover, and ⌘-click to open the entry. Nothing is added to the text itself.
 */

export interface WikiTerm {
  /** The name as written (title or alias). */
  name: string;
  id: string;
  title: string;
  kind: string;
  facts: [string, string][];
  summary: string;
  /** Words that look like this name but mean someone else ("Andreas" for Andrea). */
  notMeant?: string[];
}

interface WikiState {
  byName: Map<string, WikiTerm>;
  regex: RegExp | null;
}

export const setWikiTerms = StateEffect.define<WikiTerm[]>();

function escape(text: string): string {
  return text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

export function wikiState(terms: WikiTerm[]): WikiState {
  const byName = new Map(terms.map((t) => [t.name, t]));
  const names = [...byName.keys()].sort((a, b) => b.length - a.length);
  const regex = names.length
    ? // Genitive s, English-style 's, and for names on s, ß, x, z the old -ens ("Hansens").
      new RegExp(`(?<![\\p{L}\\p{N}])(${names.map(escape).join("|")})(?:s|’s|'s|(?<=[sßxzSXZ])ens)?(?![\\p{L}\\p{N}])`, "gu")
    : null;
  return { byName, regex };
}

export const wikiField = StateField.define<WikiState>({
  create: () => wikiState([]),
  update(value, tr) {
    for (const effect of tr.effects) {
      if (effect.is(setWikiTerms)) value = wikiState(effect.value);
    }
    return value;
  },
});

interface Found {
  from: number;
  to: number;
  term: WikiTerm;
}

function find(state: WikiState, text: string, offset: number): Found[] {
  if (!state.regex) return [];
  const found: Found[] = [];
  state.regex.lastIndex = 0;
  for (const match of text.matchAll(state.regex)) {
    const term = state.byName.get(match[1]);
    if (term && match.index !== undefined && !term.notMeant?.includes(match[0])) {
      found.push({ from: offset + match.index, to: offset + match.index + match[0].length, term });
    }
  }
  return found;
}

/** The wiki entry whose name is at `pos` (cursor inside or at either end of the name). */
export function termAt(state: EditorState, pos: number): WikiTerm | null {
  const wiki = state.field(wikiField);
  if (!wiki.regex) return null;
  const line = state.doc.lineAt(pos);
  return find(wiki, line.text, line.from).find((hit) => hit.from <= pos && pos <= hit.to)?.term ?? null;
}

function build(view: EditorView): DecorationSet {
  const state = view.state.field(wikiField);
  if (!state.regex || view.state.field(settingsField).showWikiTerms === false) return Decoration.none;
  const decorations: Range<Decoration>[] = [];
  for (const { from, to } of view.visibleRanges) {
    for (const hit of find(state, view.state.sliceDoc(from, to), from)) {
      decorations.push(
        Decoration.mark({ class: "zadur-wiki-term", attributes: { "data-wiki": hit.term.id } }).range(hit.from, hit.to),
      );
    }
  }
  return Decoration.set(decorations, true);
}

const underline = ViewPlugin.fromClass(
  class {
    decorations: DecorationSet;
    constructor(view: EditorView) {
      this.decorations = build(view);
    }
    update(update: ViewUpdate) {
      if (
        update.docChanged ||
        update.viewportChanged ||
        update.startState.field(wikiField) !== update.state.field(wikiField) ||
        update.startState.field(settingsField) !== update.state.field(settingsField)
      ) {
        this.decorations = build(update.view);
      }
    }
  },
  { decorations: (plugin) => plugin.decorations },
);

const kindLabels: Record<string, string> = { character: "Figur", place: "Ort", term: "Begriff", note: "Notiz" };

function card(term: WikiTerm, open: (id: string) => void): HTMLElement {
  const dom = document.createElement("div");
  dom.className = "zadur-wiki-card";
  const head = dom.appendChild(document.createElement("div"));
  head.className = "zadur-wiki-card-head";
  head.append(Object.assign(document.createElement("strong"), { textContent: term.title }));
  head.append(Object.assign(document.createElement("span"), { textContent: kindLabels[term.kind] ?? term.kind }));
  if (term.facts.length) {
    const table = dom.appendChild(document.createElement("dl"));
    for (const [key, value] of term.facts) {
      table.append(Object.assign(document.createElement("dt"), { textContent: key }));
      table.append(Object.assign(document.createElement("dd"), { textContent: value.replace(/\[\[|\]\]/g, "") }));
    }
  }
  if (term.summary) {
    dom.append(Object.assign(document.createElement("p"), { textContent: term.summary }));
  }
  const link = dom.appendChild(document.createElement("button"));
  link.type = "button";
  link.textContent = "Im Wiki öffnen  ⌘-Klick";
  link.addEventListener("mousedown", (event) => {
    event.preventDefault();
    open(term.id);
  });
  return dom;
}

/** What last moved or pressed over the text. A tap ("touch") brings WebKit's emulated mouse
 *  events, which would open the card under the finger and leave it over the text; on iPad and
 *  iPhone the bar above the keyboard opens the entry instead. A trackpad or mouse is "mouse". */
let lastPointer = "mouse";

export function wikiExtensions(open: (id: string) => void): Extension[] {
  return [
    underline,
    hoverTooltip(
      (view, pos) => {
        if (lastPointer !== "mouse") return null;
        const state = view.state.field(wikiField);
        if (!state.regex || view.state.field(settingsField).showWikiTerms === false) return null;
        const line = view.state.doc.lineAt(pos);
        const hit = find(state, line.text, line.from).find((h) => h.from <= pos && pos <= h.to);
        if (!hit) return null;
        return { pos: hit.from, end: hit.to, above: true, create: () => ({ dom: card(hit.term, open) }) };
      },
      { hoverTime: 450 },
    ),
    EditorView.domEventHandlers({
      pointerdown(event) {
        lastPointer = event.pointerType;
        return false;
      },
      pointermove(event) {
        lastPointer = event.pointerType;
        return false;
      },
      mousedown(event) {
        if (!event.metaKey) return false;
        const target = (event.target as HTMLElement).closest<HTMLElement>(".zadur-wiki-term");
        const id = target?.dataset.wiki;
        if (!id) return false;
        event.preventDefault();
        open(id);
        return true;
      },
    }),
  ];
}
