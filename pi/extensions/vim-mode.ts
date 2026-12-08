/**
 * vim-mode: modal focus between the transcript (NORMAL) and the prompt (INSERT).
 *
 * NORMAL mode works like tmux copy-mode-vi: a block cursor on the transcript.
 *   h j k l          cursor left / down / up / right (scrolls at the edges)
 *   w b e  W B E     word motions
 *   0 ^ $            line start / first non-blank / line end
 *   H M L            top / middle / bottom of the screen
 *   gg / G           top / bottom of the transcript (G re-enables follow)
 *   ctrl+e / ctrl+y  scroll 1 line;  ctrl+d / ctrl+u half page;  ctrl+f / ctrl+b page
 *   { / }            previous / next user prompt
 *   / and ?          search forward / backward; Enter confirms, cursor jumps to the match
 *   n / N            next / previous match
 *   counts           5j, 3w, ...
 * Selection and copy:
 *   v                toggle the selection between characters and whole lines (no selection:
 *                    start a character selection)
 *   V                select whole lines
 *   o                jump to the other end of the selection
 *   y / Enter        copy to the system clipboard (and the tmux buffer inside tmux),
 *                    then leave NORMAL mode and jump to the bottom, like copy-pipe-and-cancel
 *   Esc              clear the selection; else close the search; else focus the session picker
 *                    (pi-fleet `sessions` action). Never interrupts the agent (ctrl+c does) and
 *                    never rewinds (/rewind does).
 *   Enter            copy selection in VISUAL mode; enter INSERT mode in NORMAL mode (never sends
 *                    the prompt from NORMAL mode)
 *   q                leave NORMAL mode and jump to the bottom
 *   p                paste the last copy into the prompt (INSERT mode)
 *   i a I A          enter INSERT mode
 *   Enter (no selection) and other ctrl/alt/arrow keys pass through to pi as usual
 * Leader (Space, NORMAL mode only), run by the pi-fleet extension (docs/pi-fleet-design.md §12,
 * docs/pi-deck-design.md §15):
 *   Space f f/g/b    file picker: all / git files / files touched in this session
 *   Space f s        grep;  Space f h  slash commands (inserted into the prompt)
 *   Space g s        :Git (fugitive) in the paired nvim;  Space t  tool output picker
 *   The mode line shows ␣… while pending; any other key, Esc or 1 s without a key cancels.
 *
 * INSERT mode: everything goes to the prompt. Esc -> NORMAL.
 *   ctrl+p / ctrl+n act as up / down (previous/next line, history, autocomplete menu).
 *   Tab while the agent works queues the prompt as a follow-up (idle: autocomplete as usual).
 *   Up (or ctrl+p) on the first line with messages queued restores them into the prompt.
 *
 * Both modes: ctrl+c interrupts the agent while it is working (pi's default only clears
 * the prompt); when idle it clears the prompt / exits on a double press as usual.
 *
 * /rewind: pick an earlier prompt on the active branch and rewind in-place via
 * ctx.navigateTree (same session file, no duplicate .jsonl; puts the prompt back in the
 * editor). /fork remains available when you want a separate branched session file.
 *
 * Pi has a single custom-editor slot. Instead of taking it over, this extension wraps
 * whatever editor another extension installs there (pi-subagent-manager's Left/Right
 * agent navigation) and adds the vim layer on top of it. See hookEditorSlot().
 *
 * Also recolors transcript search matches (see SEARCH_MATCH / SEARCH_CURRENT).
 *
 * Requires fullscreen (alt-screen) mode; transcript scrolling does not exist otherwise.
 * No plain-letter keys may be bound in keybindings.json: the transcript key handler
 * runs before the editor and would steal them in INSERT mode.
 */

import { execFile, spawn } from "node:child_process";
import { CustomEditor, type ExtensionAPI } from "@earendil-works/pi-coding-agent";
import {
	isKeyRelease,
	matchesKey,
	sliceByColumn,
	stripTerminalSequences,
	truncateToWidth,
	visibleWidth,
} from "@earendil-works/pi-tui";

type Mode = "normal" | "insert";
type Pt = { row: number; col: number };
type Cell = { start: number; end: number; ch: string };

// Transcript search highlights. 256-color cube indexes (16-231) are not remapped by
// terminal color schemes, so these look the same on any theme or background.
// Matches: black on bright yellow (like vim Search); current match: bold black on magenta.
const SEARCH_MATCH = { fg: 16, bg: 226 };
const SEARCH_CURRENT = { fg: 16, bg: 201 };
// Copy-mode selection: black on light blue. Cursor: reverse video (looks like the terminal cursor).
const SELECTION = "\x1b[0;38;5;16;48;5;117m";
const CURSOR = "\x1b[0;7m";
const RESET = "\x1b[0m";
// pi-tui wraps the prompt's fake cursor in these (tui.js renderFakeCursor).
const FAKE_CURSOR_START = "\x1b_pi:fc\x07";
const FAKE_CURSOR_END = "\x1b_pi:/fc\x07";
const FOCUS_IN = "\x1b[I";
const FOCUS_OUT = "\x1b[O";

const graphemes = new Intl.Segmenter(undefined, { granularity: "grapheme" });

// Shared across editor instances so search-confirm and the render hook can find it.
let currentEditor: any;
let focusEventSeen = false;
// True while the agent is working (set from the extension context in session_start).
let agentBusy: () => boolean = () => false;
let hasQueued: () => boolean = () => false;
// Runs a leader action (set in session_start: emits pi-fleet:action on pi.events).
let leaderAction: (name: string, opts?: { silent?: boolean }) => void = () => {};

/** The leader key (NORMAL mode). */
export const LEADER_KEY = " ";
/** Leader key sequences (after Space) and the pi-fleet action each one emits. */
export const LEADER_MAPS: Readonly<Record<string, string>> = {
	ff: "files",
	fg: "git-files",
	fb: "session-files",
	fs: "grep",
	fh: "commands",
	gs: "git-status",
	t: "tool-output",
};
export const LEADER_TIMEOUT_MS = 1000;
/** pi.events channel; the handler sets `handled = true` synchronously when it takes the action. */
export const FLEET_ACTION_EVENT = "pi-fleet:action";
/** pi.events channel; lets pi-fleet's control socket switch vim mode (e.g. normal on focus from deck). */
export const VIM_MODE_EVENT = "pi-fleet:vim-mode";

function findBox(box: any, scrollView: any): any {
	if (!box) return undefined;
	if (box.scrollView === scrollView) return box;
	for (const child of box.children ?? []) {
		const hit = findBox(child, scrollView);
		if (hit) return hit;
	}
	return undefined;
}

function toCells(line: string): Cell[] {
	const cells: Cell[] = [];
	let col = 0;
	for (const { segment } of graphemes.segment(stripTerminalSequences(line))) {
		const w = visibleWidth(segment);
		if (w === 0) continue;
		cells.push({ start: col, end: col + w, ch: segment });
		col += w;
	}
	return cells;
}

// Width of a line's text without trailing spaces.
function textWidth(cells: Cell[]): number {
	for (let i = cells.length - 1; i >= 0; i--) if (cells[i]!.ch.trim()) return cells[i]!.end;
	return 0;
}

function charClass(ch: string, big: boolean): number {
	if (!ch.trim()) return 0;
	if (big) return 1;
	return /[\p{L}\p{N}_]/u.test(ch) ? 1 : 2;
}

function isImageLine(line: string): boolean {
	return line.includes("\x1b_G") || line.includes("\x1b]1337;File");
}

// The vim layer as a mixin over any CustomEditor subclass. Instances are created by the
// base class's own factory and then re-prototyped (see vimify), so the constructor never
// runs: all state is set up in initVim() and fields are `declare`d only.
// biome-ignore lint: mixin
function withVim(Base: any) {
	return class VimModeEditor extends Base {
	declare mode: Mode;
	declare searchDir: 1 | -1;
	declare cursor: Pt | undefined;
	declare anchor: Pt | undefined; // selection start; undefined = no selection
	declare lineSelect: boolean;
	declare pendingSearchJump: boolean;
	declare pendingG: boolean;
	declare leader: string | undefined; // keys typed after the leader (Space); undefined = no leader pending
	declare leaderTimer: ReturnType<typeof setTimeout> | undefined;
	declare count: string;
	declare wantCol: number;
	declare lastCopy: string;
	declare screen: any;
	declare cellCache: Map<number, Cell[]>;
	declare terminalFocused: boolean;

	initVim(tui: any): void {
		this.mode = "insert";
		this.searchDir = 1;
		this.cursor = undefined;
		this.anchor = undefined;
		this.lineSelect = false;
		this.pendingSearchJump = false;
		this.pendingG = false;
		this.leader = undefined;
		this.leaderTimer = undefined;
		this.count = "";
		this.wantCol = 0;
		this.lastCopy = currentEditor?.lastCopy ?? "";
		this.screen = tui;
		this.cellCache = new Map();
		this.terminalFocused = currentEditor?.terminalFocused ?? tui?.__vimCurrentEditor?.terminalFocused ?? true;
		currentEditor = this;
		if (tui) tui.__vimCurrentEditor = this;
	}

	setTerminalFocused(focused: boolean): void {
		if (this.terminalFocused === focused) return;
		this.terminalFocused = focused;
		this.screen?.requestRender?.();
	}

	// ---- transcript geometry ----

	private canScroll(): boolean {
		return typeof this.screen?.scrollBy === "function";
	}

	private view(): any {
		return this.screen.getPrimaryScrollView?.();
	}

	private contentLines(): string[] | undefined {
		const layout = this.screen.currentLayout;
		if (!layout) return undefined;
		return findBox(layout.root, this.view())?.scrollContentLines;
	}

	private cells(row: number): Cell[] {
		let c = this.cellCache.get(row);
		if (!c) {
			c = toCells(this.contentLines()?.[row] ?? "");
			this.cellCache.set(row, c);
		}
		return c;
	}

	private viewportHeight(): number {
		return this.view()?.viewportHeight ?? 20;
	}

	// Snap a column to the start of the character under it, within the line's text.
	private snapCol(row: number, col: number): number {
		const cells = this.cells(row);
		if (cells.length === 0) return 0;
		for (const c of cells) if (col < c.end) return c.start;
		return cells[cells.length - 1]!.start;
	}

	private cellIndex(p: Pt): number {
		const cells = this.cells(p.row);
		const i = cells.findIndex((c) => p.col < c.end);
		return i < 0 ? Math.max(0, cells.length - 1) : i;
	}

	// Put the cursor back on screen (after wheel scrolling or new output), creating it if needed.
	private ensureCursor(total: number): Pt {
		const top = this.view().scrollTop;
		const bottom = Math.min(total - 1, top + this.viewportHeight() - 1);
		if (!this.cursor) {
			let row = bottom;
			while (row > top && textWidth(this.cells(row)) === 0) row--;
			this.cursor = { row, col: 0 };
			this.wantCol = 0;
		} else if (this.cursor.row < top || this.cursor.row > bottom) {
			const row = Math.max(top, Math.min(bottom, this.cursor.row));
			this.cursor = { row, col: this.snapCol(row, this.wantCol) };
		}
		return this.cursor;
	}

	private reveal(row: number): void {
		const top = this.view().scrollTop;
		const h = this.viewportHeight();
		if (row < top) this.screen.scrollBy(row - top);
		else if (row > top + h - 1) this.screen.scrollBy(row - (top + h - 1));
	}

	private moveTo(row: number, col: number, keepWant = false): void {
		const total = this.contentLines()?.length ?? 0;
		if (total === 0) return;
		row = Math.max(0, Math.min(total - 1, row));
		this.cursor = { row, col: this.snapCol(row, col) };
		if (!keepWant) this.wantCol = this.cursor.col;
		this.reveal(row);
		this.screen.requestRender?.();
	}

	// Scroll the view and carry the cursor by the same amount (tmux halfpage/page behavior).
	private scrollWithCursor(delta: number): void {
		const before = this.view().scrollTop;
		this.screen.scrollBy(delta);
		const moved = this.view().scrollTop - before;
		const c = this.cursor!;
		const total = this.contentLines()?.length ?? 0;
		const row = Math.max(0, Math.min(total - 1, c.row + (moved === 0 ? delta : moved)));
		this.moveTo(row, this.wantCol, true);
	}

	// ---- word motions ----

	private next(p: { row: number; i: number }, total: number) {
		if (p.i + 1 < this.cells(p.row).length) return { row: p.row, i: p.i + 1 };
		return p.row + 1 < total ? { row: p.row + 1, i: 0 } : undefined;
	}

	private prev(p: { row: number; i: number }) {
		if (p.i > 0) return { row: p.row, i: p.i - 1 };
		if (p.row === 0) return undefined;
		return { row: p.row - 1, i: Math.max(0, this.cells(p.row - 1).length - 1) };
	}

	private cls(p: { row: number; i: number }, big: boolean): number {
		const c = this.cells(p.row)[p.i];
		return c ? charClass(c.ch, big) : 0;
	}

	private wordMotion(kind: "w" | "b" | "e", big: boolean, total: number): void {
		let p = { row: this.cursor!.row, i: this.cellIndex(this.cursor!) };
		let n: { row: number; i: number } | undefined;
		if (kind === "w") {
			const c0 = this.cls(p, big);
			if (c0 !== 0) {
				for (;;) {
					n = this.next(p, total);
					if (!n) break;
					const crossed = n.row !== p.row;
					p = n;
					if (crossed || this.cls(p, big) !== c0) break;
				}
			}
			while (this.cls(p, big) === 0 && (n = this.next(p, total))) p = n;
		} else {
			const step = (q: { row: number; i: number }) => (kind === "e" ? this.next(q, total) : this.prev(q));
			if ((n = step(p))) p = n;
			while (this.cls(p, big) === 0 && (n = step(p))) p = n;
			const c = this.cls(p, big);
			while ((n = step(p)) && n.row === p.row && this.cls(n, big) === c) p = n;
		}
		this.moveTo(p.row, this.cells(p.row)[p.i]?.start ?? 0);
	}

	// ---- selection ----

	private selection(): { start: Pt; end: Pt } | undefined {
		if (!this.anchor || !this.cursor) return undefined;
		const a = this.anchor;
		const c = this.cursor;
		const aFirst = a.row < c.row || (a.row === c.row && a.col <= c.col);
		return aFirst ? { start: a, end: c } : { start: c, end: a };
	}

	// Cell columns [from, to) selected on a row, or undefined.
	selectedColumns(row: number): [number, number] | undefined {
		const sel = this.selection();
		if (!sel || row < sel.start.row || row > sel.end.row) return undefined;
		const cells = this.cells(row);
		const lineEnd = textWidth(cells);
		if (this.lineSelect) return [0, lineEnd];
		const endOf = (p: Pt) => {
			const cell = this.cells(p.row).find((x) => p.col < x.end);
			return cell ? cell.end : p.col + 1;
		};
		const from = row === sel.start.row ? sel.start.col : 0;
		const to = row === sel.end.row ? endOf(sel.end) : lineEnd;
		return [from, Math.max(from, to)];
	}

	private selectionText(): string {
		const sel = this.selection();
		const lines = this.contentLines();
		if (!sel || !lines) return "";
		const out: string[] = [];
		for (let row = sel.start.row; row <= sel.end.row; row++) {
			const cols = this.selectedColumns(row);
			if (!cols) continue;
			const text = sliceByColumn(lines[row] ?? "", cols[0], Math.max(0, cols[1] - cols[0]), true);
			out.push(stripTerminalSequences(text).trimEnd());
		}
		return out.join("\n");
	}

	private clearSelection(): void {
		this.anchor = undefined;
		this.lineSelect = false;
	}

	private copySelection(): void {
		const text = this.selectionText();
		if (!text) return;
		this.lastCopy = text;
		void this.screen.copyTextToClipboard?.(text); // pi's clipboard path; flashes "Copied!"
		if (process.env.TMUX) {
			// Same buffer tmux's own `y` fills, so prefix+] pastes it.
			try {
				const p = spawn("tmux", ["load-buffer", "-"], { stdio: ["pipe", "ignore", "ignore"] });
				p.on("error", () => {});
				p.stdin.end(text);
			} catch {
				// tmux buffer is best-effort
			}
		}
		this.leaveNormal();
	}

	// tmux "cancel": back to the prompt and the live end of the transcript.
	private leaveNormal(): void {
		this.clearSelection();
		this.setMode("insert");
		if (this.canScroll()) this.screen.scrollToBottom();
	}

	setMode(mode: Mode): void {
		this.mode = mode;
		this.pendingG = false;
		this.cancelLeader();
		this.count = "";
		if (mode === "insert") this.clearSelection();
		if (mode === "normal" && this.canScroll()) {
			this.cellCache.clear();
			const total = this.contentLines()?.length ?? 0;
			if (total > 0) this.ensureCursor(total);
		}
		this.invalidate();
		this.screen.requestRender?.();
	}

	// ---- input ----

	handleInput(data: string): void {
		// ctrl+c while the agent works: interrupt, same handler as Esc (pi's onEscape).
		if (matchesKey(data, "ctrl+c") && agentBusy() && this.onEscape) {
			this.onEscape();
			return;
		}
		if (this.mode === "insert") {
			if (matchesKey(data, "escape")) {
				this.setMode("normal");
				return;
			}
			// ctrl+p/n act as up/down: previous/next line (or history at the top/bottom),
			// or move the autocomplete menu when open. Intercepted here so app.model.cycle*
			// never sees ctrl+p.
			if (matchesKey(data, "ctrl+p")) data = "\x1b[A";
			else if (matchesKey(data, "ctrl+n")) return super.handleInput("\x1b[B");
			// Tab queues the prompt as a follow-up while the agent works (otherwise: autocomplete as usual).
			if (matchesKey(data, "tab") && agentBusy() && !this.isShowingAutocomplete() && this.getText().trim()) {
				return this.actionHandlers?.get("app.message.followUp")?.();
			}
			// Up on the first line pulls queued messages back into the editor (otherwise: line up / history).
			if (matchesKey(data, "up") && hasQueued() && !this.isShowingAutocomplete() && this.getCursor().line === 0) {
				return this.actionHandlers?.get("app.message.dequeue")?.();
			}
			super.handleInput(data);
			return;
		}
		this.cellCache.clear(); // content may have changed since the last key
		this.normalKey(data);
	}

	// ---- leader (Space) ----

	private cancelLeader(): void {
		if (this.leaderTimer) clearTimeout(this.leaderTimer);
		this.leaderTimer = undefined;
		if (this.leader === undefined) return;
		this.leader = undefined;
		this.invalidate?.();
		this.screen?.requestRender?.();
	}

	// (Re)arm the timeout and redraw the mode line.
	private armLeader(keys: string): void {
		if (this.leaderTimer) clearTimeout(this.leaderTimer);
		this.leader = keys;
		this.leaderTimer = setTimeout(() => {
			this.leaderTimer = undefined;
			this.cancelLeader();
		}, LEADER_TIMEOUT_MS);
		this.leaderTimer.unref?.();
		this.invalidate?.();
		this.screen?.requestRender?.();
	}

	// A key while the leader is pending: run a complete mapping, wait for more keys on a
	// prefix of one, and drop anything else (Esc included) without replaying it.
	private leaderKey(data: string): void {
		const keys = this.leader + data;
		const action = data.length === 1 ? LEADER_MAPS[keys] : undefined;
		if (action) {
			this.cancelLeader();
			leaderAction(action);
			return;
		}
		if (data.length === 1 && Object.keys(LEADER_MAPS).some((k) => k.startsWith(keys))) {
			this.armLeader(keys);
			return;
		}
		this.cancelLeader();
	}

	private normalKey(data: string): void {
		const s = this.screen;

		if (this.leader !== undefined) return this.leaderKey(data);
		// Space may arrive as a CSI-u sequence (kitty keyboard protocol).
		if (data === LEADER_KEY || matchesKey(data, "space")) {
			// Counts are not applied to leader maps.
			this.pendingG = false;
			this.count = "";
			this.armLeader("");
			return;
		}

		if (matchesKey(data, "escape")) {
			this.pendingG = false;
			this.count = "";
			if (this.anchor) {
				this.clearSelection();
				s.requestRender?.();
				return;
			}
			if (s.activeSearch) {
				s.closeSearch();
				return;
			}
			// Never interrupt here: ctrl+c does. From plain NORMAL mode, jump to the session picker.
			leaderAction("sessions", { silent: true });
			return;
		}

		if (matchesKey(data, "enter")) {
			if (this.anchor) return this.copySelection();
			this.setMode("insert");
			return;
		}

		switch (data) {
			case "i":
				this.setMode("insert");
				return;
			case "a":
				this.setMode("insert");
				super.handleInput("\x1b[C");
				return;
			case "I":
				this.setMode("insert");
				super.handleInput("\x1b[H");
				return;
			case "A":
				this.setMode("insert");
				super.handleInput("\x1b[F");
				return;
			case "q":
				this.leaveNormal();
				return;
			case "p":
				if (this.lastCopy) {
					this.setMode("insert");
					super.handleInput(`\x1b[200~${this.lastCopy}\x1b[201~`);
				}
				return;
		}

		const total = this.canScroll() ? (this.contentLines()?.length ?? 0) : 0;
		if (total === 0) {
			if (data.length === 1 && data.charCodeAt(0) >= 32) return;
			super.handleInput(data);
			return;
		}

		// Counts: 1-9 start one, 0 continues it (a bare 0 is "line start").
		if (/^[1-9]$/.test(data) || (data === "0" && this.count)) {
			this.count += data;
			return;
		}
		const n = Math.max(1, Math.min(100000, parseInt(this.count || "1", 10)));
		this.count = "";

		if (data === "g") {
			if (this.pendingG) {
				this.pendingG = false;
				this.ensureCursor(total);
				this.moveTo(0, 0);
				s.scrollToTop();
			} else {
				this.pendingG = true;
			}
			return;
		}
		this.pendingG = false;

		const c = this.ensureCursor(total);
		const h = this.viewportHeight();
		const top = this.view().scrollTop;
		const half = Math.max(1, Math.floor(h / 2));
		const page = Math.max(1, h - 2);
		const cells = this.cells(c.row);
		const idx = this.cellIndex(c);

		switch (data) {
			case "j":
				return this.moveTo(c.row + n, this.wantCol, true);
			case "k":
				return this.moveTo(c.row - n, this.wantCol, true);
			case "h":
				return this.moveTo(c.row, cells[Math.max(0, idx - n)]?.start ?? 0);
			case "l":
				return this.moveTo(c.row, cells[Math.min(cells.length - 1, idx + n)]?.start ?? 0);
			case "0":
				return this.moveTo(c.row, 0);
			case "^": {
				const first = cells.find((x) => x.ch.trim());
				return this.moveTo(c.row, first?.start ?? 0);
			}
			case "$":
				this.moveTo(c.row, Math.max(0, textWidth(cells) - 1));
				this.wantCol = Number.MAX_SAFE_INTEGER;
				return;
			case "w":
			case "b":
			case "e":
			case "W":
			case "B":
			case "E": {
				const kind = data.toLowerCase() as "w" | "b" | "e";
				for (let k = 0; k < n; k++) this.wordMotion(kind, data !== kind, total);
				return;
			}
			case "H":
				return this.moveTo(top, this.wantCol, true);
			case "M":
				return this.moveTo(top + Math.floor((Math.min(h, total - top) - 1) / 2), this.wantCol, true);
			case "L":
				return this.moveTo(Math.min(total - 1, top + h - 1), this.wantCol, true);
			case "G": {
				let row = total - 1;
				while (row > 0 && textWidth(this.cells(row)) === 0) row--;
				this.moveTo(row, 0);
				s.scrollToBottom();
				return;
			}
			case "{":
			case "}":
				for (let k = 0; k < n; k++) s.scrollToPrompt(data === "{" ? -1 : 1);
				return this.moveTo(this.view().scrollTop, 0);
			case "v":
				// With a selection: characters <-> whole lines, same anchor; else start one.
				if (this.anchor) this.lineSelect = !this.lineSelect;
				else {
					this.anchor = { ...c };
					this.lineSelect = false;
				}
				s.requestRender?.();
				return;
			case "V":
				this.anchor = { ...c };
				this.lineSelect = data === "V";
				s.requestRender?.();
				return;
			case "o":
				if (this.anchor) {
					const a = this.anchor;
					this.anchor = { ...c };
					this.moveTo(a.row, a.col);
				}
				return;
			case "y":
				this.copySelection();
				return;
			case "/":
			case "?":
				this.searchDir = data === "/" ? 1 : -1;
				if (s.activeSearch) s.closeSearch();
				s.toggleSearch(); // opens overlay and focuses it
				return;
			case "n":
			case "N":
				if (s.activeSearch) {
					s.navigateSearch(data === "n" ? this.searchDir : -this.searchDir);
					this.pendingSearchJump = true;
				}
				return;
		}

		if (matchesKey(data, "ctrl+e")) return this.scrollKeepCursor(n);
		if (matchesKey(data, "ctrl+y")) return this.scrollKeepCursor(-n);
		if (matchesKey(data, "ctrl+d")) return this.scrollWithCursor(half);
		if (matchesKey(data, "ctrl+u")) return this.scrollWithCursor(-half);
		if (matchesKey(data, "ctrl+f")) return this.scrollWithCursor(page);
		if (matchesKey(data, "ctrl+b")) return this.scrollWithCursor(-page);

		// Swallow other printable characters; pass control keys (enter, ctrl+c, ...) to pi.
		if (data.length === 1 && data.charCodeAt(0) >= 32) return;
		super.handleInput(data);
	}

	// ctrl+e / ctrl+y: move the view, leave the cursor where it is unless it falls off screen.
	private scrollKeepCursor(delta: number): void {
		this.screen.scrollBy(delta);
		this.ensureCursor(this.contentLines()?.length ?? 0);
		this.screen.requestRender?.();
	}

	render(width: number): string[] {
		installCopyLayer(this.screen);
		let lines = super.render(width);
		if (lines.length === 0) return lines;
		// One cursor at a time: hide the prompt's block cursor while the transcript has it,
		// or while this pane/terminal is unfocused (e.g. browsing the deck session picker).
		if (this.mode === "normal" || !this.terminalFocused) {
			lines = lines.map((l) => l.split(FAKE_CURSOR_START).join("").split(FAKE_CURSOR_END).join(""));
		}
		let label = " INSERT ";
		if (this.mode === "normal") {
			label = this.leader !== undefined ? ` ␣${this.leader}… ` : !this.anchor ? " NORMAL " : this.lineSelect ? " V-LINE " : " VISUAL ";
		}
		const last = lines.length - 1;
		if (visibleWidth(lines[last]!) >= label.length) {
			lines[last] = truncateToWidth(lines[last]!, width - label.length, "") + label;
		}
		return lines;
	}
	};
}

// ---- composing with other editors ----

const vimClasses = new WeakMap<object, any>();

// Turn an editor built by someone else's factory into a vim editor of the same class.
function vimify(editor: any, tui: any): any {
	if (!editor || !("actionHandlers" in editor) || typeof editor.initVim === "function") return editor;
	const Base = Object.getPrototypeOf(editor).constructor;
	let Cls = vimClasses.get(Base);
	if (!Cls) {
		Cls = withVim(Base);
		vimClasses.set(Base, Cls);
	}
	Object.setPrototypeOf(editor, Cls.prototype);
	editor.initVim(tui);
	return editor;
}

type Factory = (tui: any, theme: any, keybindings: any) => any;

// Own pi's single editor slot while letting other extensions "install" theirs: their
// factory becomes the base we wrap, and getEditorComponent() reports it back to them so
// ownership checks (e.g. pi-subagent-manager's) still pass. Works in either load order.
function hookEditorSlot(ui: any, makeVim: (base: Factory | undefined) => Factory): void {
	const orig = (ui.__vimOrig ??= { set: ui.setEditorComponent, get: ui.getEditorComponent });
	const current = orig.get.call(ui);
	let base: Factory | undefined = current && !current.__vim ? current : ui.__vimBase;
	const install = () => {
		const factory: any = makeVim(base);
		factory.__vim = true;
		orig.set.call(ui, factory);
	};
	ui.setEditorComponent = (factory: Factory | undefined) => {
		base = factory;
		ui.__vimBase = factory;
		install();
	};
	ui.getEditorComponent = () => base;
	install();
}

// ---- drawing the cursor and selection on the transcript ----

function paintCells(line: string, from: number, to: number, style: string): string {
	const width = visibleWidth(line);
	if (to > width) line += " ".repeat(to - width);
	const before = sliceByColumn(line, 0, from, true);
	const mid = stripTerminalSequences(sliceByColumn(line, from, to - from, true)) || " ";
	const after = sliceByColumn(line, to, Math.max(0, visibleWidth(line) - to), true);
	return `${before}${style}${mid}${RESET}${after}`;
}

function drawCopyLayer(tui: any, screen: string[], layout: any): string[] {
	const ed = currentEditor;
	if (!ed || ed.mode !== "normal" || !layout) return screen;
	const view = layout.primaryScrollView ?? tui.implicitScrollView;
	const box = findBox(layout.root, view);
	if (!box?.scrollContentLines) return screen;

	if (ed.pendingSearchJump) {
		ed.pendingSearchJump = false;
		const search = tui.activeSearch;
		const seg = search?.matches?.[search.selectedIndex]?.segments?.[0];
		if (seg) ed.cursor = { row: seg.row, col: seg.startCol ?? 0 };
	}

	const total = box.scrollContentLines.length;
	if (total === 0) return screen;
	const top = view.scrollTop;
	const firstRow = Math.max(0, box.rect.y, box.clip.y);
	const lastRow = Math.min(screen.length - 1, box.rect.y + box.rect.height - 1, box.clip.y + box.clip.height - 1);
	if (lastRow < firstRow) return screen;
	const minVisRow = top + firstRow - box.rect.y;
	const maxVisRow = Math.min(total - 1, top + lastRow - box.rect.y);
	if (maxVisRow < minVisRow) return screen;

	// If setMode("normal") ran before layout was ready, or new output / wheel scrolling pushed
	// the cursor off-screen, pull it back into the visible viewport so it never disappears.
	if (!ed.cursor) {
		let row = maxVisRow;
		while (row > minVisRow && textWidth(toCells(box.scrollContentLines[row] ?? "")) === 0) row--;
		ed.cursor = { row, col: 0 };
		ed.wantCol = 0;
	} else if (!ed.anchor && (ed.cursor.row < minVisRow || ed.cursor.row > maxVisRow)) {
		const row = Math.max(minVisRow, Math.min(maxVisRow, ed.cursor.row));
		const cells = toCells(box.scrollContentLines[row] ?? "");
		const hit = cells.find((c) => ed.wantCol < c.end);
		const col = cells.length === 0 ? 0 : hit ? hit.start : cells[cells.length - 1]!.start;
		ed.cursor = { row, col };
	}

	const maxCol = Math.min(box.rect.width, box.clip.x + box.clip.width - box.rect.x);
	const out = [...screen];
	for (let y = firstRow; y <= lastRow; y++) {
		const row = top + y - box.rect.y;
		let line = out[y] ?? "";
		if (isImageLine(line)) continue;
		const cols = ed.selectedColumns(row);
		if (cols && cols[1] > cols[0]) {
			line = paintCells(line, box.rect.x + cols[0], box.rect.x + Math.min(maxCol, cols[1]), SELECTION);
		}
		if (ed.terminalFocused && row === ed.cursor.row && maxCol > 0) {
			const cells = toCells(box.scrollContentLines[row] ?? "");
			const col = Math.min(ed.cursor.col, maxCol - 1);
			const cell = cells.find((x) => col < x.end);
			const w = cell ? Math.min(cell.end - cell.start, maxCol - col) : 1;
			line = paintCells(line, box.rect.x + col, box.rect.x + col + Math.max(1, w), CURSOR);
		}
		out[y] = line;
	}
	return out;
}

// Runs right after pi's own (mouse) selection highlight, before flashes are composited.
// Stored on `tui` so `/reload` (a fresh module instance sharing the same TUI) updates the active
// handler instead of leaving `tui.applySelection` bound to the previous module's stale closure.
function installCopyLayer(tui: any): void {
	if (!tui || typeof tui.applySelection !== "function") return;
	tui.__vimDrawCopyLayer = drawCopyLayer;
	if (tui.__vimCopyLayerV2) return;
	const original = tui.applySelection;
	tui.applySelection = function (this: any, screen: string[], layout?: any) {
		const result = original.call(this, screen, layout);
		try {
			return tui.__vimDrawCopyLayer(this, result, layout ?? this.currentLayout);
		} catch {
			return result;
		}
	};
	tui.__vimCopyLayer = true;
	tui.__vimCopyLayerV2 = true;
}

// Track terminal/pane focus (\x1b[I / \x1b[O) so both cursors disappear when another pane (e.g.
// the deck session picker) is active. AltScreenTUI's handleViewportInput consumes focus events
// before later inputListeners see them, so wrap it when present.
function installFocusHook(tui: any): void {
	if (!tui) return;
	tui.__vimOnFocus = (data: string) => {
		if (data !== FOCUS_IN && data !== FOCUS_OUT) return false;
		focusEventSeen = true;
		currentEditor?.setTerminalFocused(data === FOCUS_IN);
		return true;
	};
	if (tui.__vimFocusHookV2) return;
	if (typeof tui.handleViewportInput === "function") {
		const original = tui.handleViewportInput;
		tui.handleViewportInput = function (this: any, data: string) {
			tui.__vimOnFocus?.(data);
			return original.call(this, data);
		};
	} else if (typeof tui.addInputListener === "function") {
		tui.addInputListener((data: string) => (tui.__vimOnFocus?.(data) ? { consume: true } : undefined));
	}
	tui.__vimFocusHook = true;
	tui.__vimFocusHookV2 = true;
}

function setSearchHighlight(tui: any): void {
	if (!("searchMatchStyle" in tui)) return; // only exists in fullscreen mode
	const paint = (c: { fg: number; bg: number }, bold: boolean) => (text: string) =>
		`\x1b[${bold ? "1;" : ""}38;5;${c.fg};48;5;${c.bg}m${text}\x1b[${bold ? "22;" : ""}39;49m`;
	tui.searchMatchStyle = paint(SEARCH_MATCH, false);
	tui.searchCurrentMatchStyle = paint(SEARCH_CURRENT, true);
}

function userMessageText(content: unknown): string {
	if (typeof content === "string") return content;
	if (!Array.isArray(content)) return "";
	return content
		.filter((b: any) => b?.type === "text" && typeof b.text === "string")
		.map((b: any) => b.text)
		.join("");
}

export default function (pi: ExtensionAPI) {
	pi.events.on(VIM_MODE_EVENT, (data: any) => {
		const mode = data?.mode;
		if ((mode === "normal" || mode === "insert") && currentEditor && currentEditor.mode !== mode) {
			currentEditor.setMode(mode);
		}
	});
	// Rewind in-place via navigateTree (branches inside the same .jsonl, restores the prompt
	// to the editor) rather than forking to a new session file.
	pi.registerCommand("rewind", {
		description: "Rewind to an earlier prompt in-place (no new session file)",
		handler: async (_args, ctx) => {
			if (!ctx.hasUI) return;
			const branch = (ctx.sessionManager?.getBranch?.() ?? []) as any[];
			const prompts: { entryId: string; text: string }[] = [];
			for (const entry of branch) {
				if (entry?.type !== "message" || entry.message?.role !== "user" || typeof entry.id !== "string") continue;
				const text = userMessageText(entry.message.content).trim();
				if (text) prompts.push({ entryId: entry.id, text });
			}
			if (!prompts.length) {
				ctx.ui.notify("/rewind: no earlier prompts in this session", "warning");
				return;
			}
			// Newest first so Enter immediately rewinds the last prompt.
			const items = prompts.map((p, i) => {
				const oneLine = p.text.replace(/\s+/g, " ").trim();
				const preview = oneLine.length > 80 ? `${oneLine.slice(0, 79)}…` : oneLine;
				return { entryId: p.entryId, label: `#${i + 1}  ${preview}` };
			}).reverse();
			const choice = await ctx.ui.select(
				"Rewind to prompt (branches in-place):",
				items.map((x) => x.label),
			);
			if (!choice) return;
			const target = items.find((x) => x.label === choice);
			if (!target) return;
			await ctx.navigateTree(target.entryId, { summarize: false });
		},
	});
	pi.on("session_start", (_event, ctx) => {
		if (!ctx.hasUI) return;

		agentBusy = () => !ctx.isIdle();
		hasQueued = () => ctx.hasPendingMessages();
		leaderAction = (name, opts) => {
			const event = { name, handled: false };
			pi.events.emit(FLEET_ACTION_EVENT, event);
			if (!event.handled && !opts?.silent) ctx.ui.notify("pi-fleet not loaded", "warning");
		};

		hookEditorSlot(ctx.ui, (base) => (tui: any, theme: any, keybindings: any) => {
			const editor = vimify(base ? base(tui, theme, keybindings) : new CustomEditor(tui, theme, keybindings), tui);
			setSearchHighlight(tui);
			installCopyLayer(tui);
			installFocusHook(tui);

			// Enter inside the search box: confirm, keep highlights, return focus to NORMAL mode
			// with the cursor on the match. Registered after pi's transcript listener; works
			// because searchNext is not bound to Enter.
			if (!tui.__vimModeSearchHook && typeof tui.addInputListener === "function") {
				tui.__vimModeSearchHook = true;
				tui.addInputListener((data: string) => {
					const search = tui.activeSearch;
					if (!search?.overlay?.isFocused?.()) return undefined;
					if (!matchesKey(data, "enter")) return undefined;
					if (isKeyRelease(data)) return { consume: true };
					const ed = tui.__vimCurrentEditor;
					if (ed?.searchDir === -1) tui.navigateSearch(-1); // ? : first match above
					search.overlay.unfocus({ target: ed ?? null });
					if (ed) {
						if (ed.mode !== "normal") ed.setMode("normal");
						ed.pendingSearchJump = true;
					}
					tui.requestRender();
					return { consume: true };
				});
			}
			return editor;
		});
		// A pi spawned in the deck's pool starts unfocused and tmux does not emit FOCUS_OUT until
		// it has been focused once; query the initial pane focus state when inside tmux.
		const pane = process.env.TMUX && process.env.TMUX_PANE;
		if (pane) {
			execFile(
				"tmux",
				["display-message", "-p", "-t", pane, "#{&&:#{session_attached},#{&&:#{window_active},#{pane_active}}}"],
				{ timeout: 2000 },
				(err, stdout) => {
					if (err || focusEventSeen) return;
					if (stdout.trim() === "0") currentEditor?.setTerminalFocused(false);
				},
			);
		}
	});
}
