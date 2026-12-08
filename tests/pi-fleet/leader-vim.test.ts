// vim-mode's `,` leader (design §12, phase 8; pi-deck-design.md §15) and its selection keys: key
// strings fed to the wrapped editor (pi's real CustomEditor with the vim layer) over a fake
// transcript. Checks every map emits its pi-fleet:action, the `,…` mode line, cancel on unknown
// keys / Esc / timeout without moving or selecting, Space starting a selection, `v` toggling
// characters <-> lines, INSERT mode typing Space/,/f, and "pi-fleet not loaded".
// Resolves `@earendil-works/*` from pi's install (skipped when pi is not on PATH).
import { before, test } from "node:test";
import assert from "node:assert/strict";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { piPackages, usePackages } from "./support/view-support.ts";

const packages = piPackages();
const skip = packages ? false : "pi's packages not found (pi not on PATH)";
let vim: typeof import("../../pi/extensions/vim-mode.ts");
let KeybindingsManager: any;
let createEventBus: () => { emit(c: string, d: unknown): void; on(c: string, h: (d: unknown) => void): () => void };

before(async () => {
	if (!packages) return;
	await usePackages(packages);
	vim = await import("../../pi/extensions/vim-mode.ts");
	const dist = join(packages, "@earendil-works", "pi-coding-agent", "dist");
	({ KeybindingsManager } = await import(pathToFileURL(join(dist, "core", "keybindings.js")).href));
	({ createEventBus } = await import(pathToFileURL(join(dist, "core", "event-bus.js")).href));
});

const ESC = "\x1b";
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

/** vim-mode loaded into a fake pi; returns its editor over a 40-line transcript. */
function setup(opts: { fleet?: boolean } = {}) {
	const bus = createEventBus();
	const handlers: Record<string, (event: unknown, ctx: unknown) => unknown> = {};
	const commands: Record<string, { handler: (args: string, ctx: unknown) => Promise<void> }> = {};
	const pi: any = { on: (name: string, fn: any) => (handlers[name] = fn), events: bus, registerCommand: (name: string, opts: any) => (commands[name] = opts) };
	let idle = true;
	const actions: string[] = [];
	if (opts.fleet !== false) {
		bus.on("pi-fleet:action", (data: any) => {
			data.handled = true;
			actions.push(data.name);
		});
	}
	const notes: string[] = [];
	let factory: any;
	const ctx: any = {
		hasUI: true,
		isIdle: () => idle,
		hasPendingMessages: () => false,
		ui: {
			getEditorComponent: () => undefined,
			setEditorComponent: (f: any) => (factory = f),
			notify: (message: string) => notes.push(message),
		},
	};
	vim.default(pi);
	handlers.session_start!({}, ctx);

	const lines = Array.from({ length: 40 }, (_, i) => `row ${i} alpha beta gamma`);
	const view = { scrollTop: 30, viewportHeight: 10 };
	const scrollBy = (d: number) => (view.scrollTop = Math.max(0, Math.min(lines.length - view.viewportHeight, view.scrollTop + d)));
	const tui: any = {
		terminal: { rows: 50, columns: 100 },
		requestRender() {},
		scrollBy,
		scrollToBottom: () => (view.scrollTop = lines.length - view.viewportHeight),
		scrollToTop: () => (view.scrollTop = 0),
		getPrimaryScrollView: () => view,
		currentLayout: {
			root: { scrollView: view, scrollContentLines: lines, rect: { x: 0, y: 0, width: 80, height: 10 }, clip: { x: 0, y: 0, width: 80, height: 10 } },
			primaryScrollView: view,
		},
		// pi-tui's mouse-selection pass; vim-mode draws its cursor and selection after it.
		applySelection: (screen: string[]) => screen,
		// AltScreenTUI's viewport input handler; vim-mode wraps it to observe FOCUS_IN / FOCUS_OUT.
		handleViewportInput: () => ({ consume: true }),
	};
	const theme = { borderColor: (s: string) => s, selectList: {} };
	const editor = factory(tui, theme, new KeybindingsManager());
	const feed = (...keys: string[]) => keys.forEach((k) => editor.handleInput(k));
	const label = () => editor.render(80).at(-1) as string;
	const setIdle = (v: boolean) => (idle = v);
	return { editor, feed, actions, notes, label, view, tui, bus, commands, ctx, setIdle };
}

test("each leader map emits its pi-fleet:action from NORMAL mode", { skip }, () => {
	const expected: [string[], string][] = [
		[["f", "f"], "files"],
		[["f", "g"], "git-files"],
		[["f", "b"], "session-files"],
		[["f", "s"], "grep"],
		[["f", "h"], "commands"],
		[["g", "s"], "git-status"],
		[["t"], "tool-output"],
	];
	assert.equal(vim.LEADER_KEY, " ");
	assert.deepEqual(Object.keys(vim.LEADER_MAPS).sort(), expected.map(([k]) => k.join("")).sort());
	const { editor, feed, actions } = setup();
	feed(ESC);
	assert.equal(editor.mode, "normal");
	for (const [keys] of expected) feed(" ", ...keys);
	assert.deepEqual(actions, expected.map(([, name]) => name));
	assert.equal(editor.mode, "normal");
	assert.equal(editor.leader, undefined);
	assert.equal(editor.anchor, undefined);
});

test("removed maps: Space e / Space E / Space v do nothing (the deck list and nvim are always on screen)", { skip }, () => {
	const { editor, feed, actions } = setup();
	feed(ESC);
	const cursor = { ...editor.cursor };
	for (const k of ["e", "E", "v"]) feed(" ", k);
	assert.deepEqual(actions, []);
	assert.equal(editor.anchor, undefined);
	assert.deepEqual(editor.cursor, cursor);
});

test("mode line shows ␣… while pending; a count is dropped, not applied", { skip }, () => {
	const { editor, feed, actions, label } = setup();
	feed(ESC);
	assert.match(label(), / NORMAL $/);
	feed("3", " ");
	assert.match(label(), / ␣… $/);
	feed("f");
	assert.match(label(), / ␣f… $/);
	feed("f");
	assert.deepEqual(actions, ["files"]);
	assert.match(label(), / NORMAL $/);
	assert.equal(editor.count, "");
});

test("Space j does nothing: no action, no move, no selection, j dropped", { skip }, () => {
	const { editor, feed, actions, label } = setup();
	feed(ESC);
	const cursor = { ...editor.cursor };
	feed(" ", "j");
	assert.deepEqual(actions, []);
	assert.deepEqual(editor.cursor, cursor);
	assert.equal(editor.anchor, undefined);
	assert.equal(editor.leader, undefined);
	assert.match(label(), / NORMAL $/);
	// A prefix followed by a non-matching key cancels too (the key is not replayed).
	feed(" ", "f", "j");
	assert.deepEqual(actions, []);
	assert.deepEqual(editor.cursor, cursor);
	// Afterwards keys work normally again.
	feed("k");
	assert.equal(editor.cursor.row, cursor.row - 1);
});

test("Esc cancels the leader without interrupting or leaving NORMAL", { skip }, () => {
	const { editor, feed, actions } = setup();
	let interrupted = 0;
	feed(ESC);
	editor.onEscape = () => interrupted++;
	feed(" ", ESC);
	assert.equal(editor.leader, undefined);
	assert.equal(editor.mode, "normal");
	assert.equal(interrupted, 0);
	feed("t");
	assert.deepEqual(actions, []);
});

test("Space never selects in NORMAL; a CSI-u Space is the leader too", { skip }, () => {
	const { editor, feed, actions, label } = setup();
	feed(ESC);
	feed(" ");
	assert.equal(editor.anchor, undefined);
	assert.equal(editor.leader, "");
	feed(ESC);
	assert.equal(editor.leader, undefined);
	feed("\x1b[32u", "t");
	assert.deepEqual(actions, ["tool-output"]);
	assert.equal(editor.anchor, undefined);
	assert.match(label(), / NORMAL $/);
});

test("v toggles the selection between characters and lines (anchor kept); without one it starts a character selection", { skip }, () => {
	const { editor, feed, label } = setup();
	feed(ESC);
	const row = editor.cursor.row;
	feed("k", "v", "j");
	assert.deepEqual(editor.anchor, { row: row - 1, col: 0 });
	assert.equal(editor.lineSelect, false);
	assert.match(label(), / VISUAL $/);
	feed("v");
	assert.deepEqual(editor.anchor, { row: row - 1, col: 0 });
	assert.equal(editor.lineSelect, true);
	assert.match(label(), / V-LINE $/);
	feed("v");
	assert.deepEqual(editor.anchor, { row: row - 1, col: 0 });
	assert.equal(editor.lineSelect, false);
	assert.match(label(), / VISUAL $/);
	// V starts a line selection at the cursor.
	feed(ESC, "V");
	assert.deepEqual(editor.anchor, editor.cursor);
	assert.equal(editor.lineSelect, true);
	assert.match(label(), / V-LINE $/);
});

test("the leader works with a selection active and leaves it alone", { skip }, () => {
	const { editor, feed, actions } = setup();
	feed(ESC, "v", "k", " ", "t");
	assert.deepEqual(actions, ["tool-output"]);
	assert.ok(editor.anchor);
});

test("the leader times out after 1000 ms; the next key is a normal key", { skip, timeout: 10_000 }, async () => {
	assert.equal(vim.LEADER_TIMEOUT_MS, 1000);
	const { editor, feed, actions, label } = setup();
	feed(ESC);
	feed(" ");
	await sleep(600);
	feed("f"); // a prefix re-arms the timeout
	await sleep(600);
	assert.equal(editor.leader, "f");
	await sleep(600);
	assert.equal(editor.leader, undefined);
	assert.match(label(), / NORMAL $/);
	const row = editor.cursor.row;
	feed("f", "k"); // f is unmapped in NORMAL; k moves
	assert.deepEqual(actions, []);
	assert.equal(editor.cursor.row, row - 1);
});

test("INSERT mode never sees the leader: Space, comma and f are typed", { skip }, () => {
	const { editor, feed, actions } = setup();
	assert.equal(editor.mode, "insert");
	feed(" ", ",", " ", "f", "f", ",", "t");
	assert.equal(editor.getText(), " , ff,t");
	assert.deepEqual(actions, []);
	// `i` while the leader is pending is dropped, so it does not enter INSERT.
	feed(ESC, " ", "i");
	assert.equal(editor.mode, "normal");
	feed("i");
	assert.equal(editor.mode, "insert");
	feed("e");
	assert.equal(editor.getText(), " , ff,te");
});

test("without pi-fleet, a leader map says so", { skip }, () => {
	const { feed, notes } = setup({ fleet: false });
	feed(ESC, " ", "t");
	assert.deepEqual(notes, ["pi-fleet not loaded"]);
});

test("Esc in NORMAL jumps to the session picker (never interrupts); ctrl+c interrupts", { skip }, () => {
	const { editor, feed, setIdle, actions } = setup();
	let escapes = 0;
	editor.onEscape = () => escapes++;
	setIdle(false);
	feed(ESC); // INSERT -> NORMAL
	assert.deepEqual(actions, []);
	feed(ESC); // NORMAL -> session picker
	assert.equal(editor.mode, "normal");
	assert.equal(escapes, 0, "Esc must not reach pi's interrupt");
	assert.deepEqual(actions, ["sessions"]);
	feed("\x03"); // ctrl+c
	assert.equal(escapes, 1);
	// Idle too: Esc in NORMAL still jumps to the session picker, not pi's Esc.
	setIdle(true);
	feed(ESC);
	assert.equal(escapes, 1);
	assert.deepEqual(actions, ["sessions", "sessions"]);
});

test("Esc in NORMAL without pi-fleet is silent (no warning)", { skip }, () => {
	const { feed, notes } = setup({ fleet: false });
	feed(ESC, ESC);
	assert.deepEqual(notes, []);
});

test("Enter in NORMAL enters INSERT without submitting the prompt; VISUAL Enter still copies", { skip }, () => {
	const { editor, feed } = setup();
	let submitted = 0;
	editor.onSubmit = () => submitted++;
	feed("h", "i", ESC); // type "hi", switch to NORMAL
	assert.equal(editor.mode, "normal");
	feed("\r"); // Enter in NORMAL -> INSERT, no submit
	assert.equal(editor.mode, "insert");
	assert.equal(submitted, 0);
	assert.equal(editor.getText(), "hi");
	// VISUAL mode Enter still copies and leaves NORMAL without submitting.
	feed(ESC, "v", "\r");
	assert.equal(submitted, 0);
	assert.equal(editor.mode, "insert");
	assert.ok(editor.lastCopy);
});

test("/rewind navigates in-place via navigateTree (newest prompt first, no fork)", { skip }, async () => {
	const { commands, ctx, notes } = setup();
	assert.ok(commands.rewind, "/rewind registered");
	let branch: any[] = [];
	const navigated: Array<{ targetId: string; options: any }> = [];
	let selectChoices: string[] = [];
	let pickIndex: number | undefined = 0;
	ctx.sessionManager = { getBranch: () => branch };
	ctx.ui.select = async (_title: string, options: string[]) => {
		selectChoices = options;
		return pickIndex === undefined ? undefined : options[pickIndex];
	};
	ctx.navigateTree = async (targetId: string, options: any) => {
		navigated.push({ targetId, options });
		return { cancelled: false };
	};

	// Empty session warns and does not navigate.
	await commands.rewind!.handler("", ctx);
	assert.equal(navigated.length, 0);
	assert.equal(notes.length, 1);

	branch = [
		{ type: "message", id: "u1", message: { role: "user", content: [{ type: "text", text: "first prompt" }] } },
		{ type: "message", id: "a1", message: { role: "assistant", content: [{ type: "text", text: "reply 1" }] } },
		{ type: "message", id: "u2", message: { role: "user", content: "second prompt" } },
	];
	// Newest first: index 0 is u2.
	pickIndex = 0;
	await commands.rewind!.handler("", ctx);
	assert.deepEqual(selectChoices, ["#2  second prompt", "#1  first prompt"]);
	assert.deepEqual(navigated, [{ targetId: "u2", options: { summarize: false } }]);

	// Cancel does nothing.
	pickIndex = undefined;
	await commands.rewind!.handler("", ctx);
	assert.equal(navigated.length, 1);
});

test("pi-fleet:vim-mode event switches the editor to normal mode (used when focusing from deck)", { skip }, () => {
	const { editor, bus } = setup();
	assert.equal(editor.mode, "insert");
	bus.emit(vim.VIM_MODE_EVENT, { mode: "normal" });
	assert.equal(editor.mode, "normal");
	bus.emit(vim.VIM_MODE_EVENT, { mode: "insert" });
	assert.equal(editor.mode, "insert");
});

test("terminal focus-out hides both the INSERT prompt cursor and the NORMAL transcript cursor", { skip }, () => {
	const { editor, feed, tui } = setup();
	let renders = 0;
	tui.requestRender = () => { renders++; };

	// Focus the editor so CustomEditor emits FAKE_CURSOR_START in INSERT mode.
	editor.focused = true;
	const hasPromptCursor = () => editor.render(80).some((l: string) => l.includes("\x1b_pi:fc\x07"));
	const hasTranscriptCursor = () => {
		const screen = Array.from({ length: 10 }, (_, i) => `row ${30 + i} alpha beta gamma`);
		return tui.applySelection(screen).some((l: string) => l.includes("\x1b[0;7m"));
	};

	assert.equal(hasPromptCursor(), true);
	tui.handleViewportInput("\x1b[O");
	assert.equal(hasPromptCursor(), false);
	assert.equal(renders, 1);
	tui.handleViewportInput("\x1b[I");
	assert.equal(hasPromptCursor(), true);
	assert.equal(renders, 2);

	// NORMAL mode: transcript cursor hidden on focus-out, restored on focus-in.
	feed(ESC);
	assert.equal(editor.mode, "normal");
	assert.equal(hasPromptCursor(), false);
	assert.equal(hasTranscriptCursor(), true);
	tui.handleViewportInput("\x1b[O");
	assert.equal(hasTranscriptCursor(), false);
	tui.handleViewportInput("\x1b[I");
	assert.equal(hasTranscriptCursor(), true);
});

test("NORMAL-mode cursor stays visible when setMode ran before layout or viewport scrolled past it", { skip }, () => {
	const { editor, tui, view } = setup();
	const savedLayout = tui.currentLayout;

	// Case 1: setMode("normal") before layout is populated leaves cursor undefined until render.
	tui.currentLayout = undefined;
	editor.setMode("normal");
	assert.equal(editor.cursor, undefined);

	// First render with a layout initializes the cursor on-screen.
	tui.currentLayout = savedLayout;
	const screen = Array.from({ length: 10 }, (_, i) => `row ${30 + i} alpha beta gamma`);
	const out1 = tui.applySelection(screen);
	assert.equal(out1.some((l: string) => l.includes("\x1b[0;7m")), true);
	assert.ok(editor.cursor && editor.cursor.row >= 30 && editor.cursor.row <= 39);

	// Case 2: viewport scrolls away (new agent output or mouse wheel) while in NORMAL mode.
	view.scrollTop = 5;
	const screen2 = Array.from({ length: 10 }, (_, i) => `row ${5 + i} alpha beta gamma`);
	const out2 = tui.applySelection(screen2);
	assert.equal(out2.some((l: string) => l.includes("\x1b[0;7m")), true);
	assert.ok(editor.cursor && editor.cursor.row >= 5 && editor.cursor.row <= 14);
});

test("NORMAL-mode cursor and focus hook survive /reload (fresh module sharing the same TUI)", { skip }, async () => {
	const { tui } = setup();
	// Simulate /reload: a brand-new ES module instance of vim-mode.ts sharing the same `tui`.
	const reloaded: typeof import("../../pi/extensions/vim-mode.ts") = await import(`../../pi/extensions/vim-mode.ts?reload=${Date.now()}`);
	const bus = createEventBus();
	const handlers: Record<string, (event: unknown, ctx: unknown) => unknown> = {};
	let factory: any;
	const pi: any = { on: (name: string, fn: any) => (handlers[name] = fn), events: bus, registerCommand: () => {} };
	const ctx: any = {
		hasUI: true,
		isIdle: () => true,
		hasPendingMessages: () => false,
		ui: { getEditorComponent: () => undefined, setEditorComponent: (f: any) => (factory = f), notify: () => {} },
	};
	reloaded.default(pi);
	handlers.session_start!({}, ctx);
	const theme = { borderColor: (s: string) => s, selectList: {} };
	const editor2 = factory(tui, theme, new KeybindingsManager());

	editor2.setMode("normal");
	const screen = Array.from({ length: 10 }, (_, i) => `row ${30 + i} alpha beta gamma`);
	assert.equal(tui.applySelection(screen).some((l: string) => l.includes("\x1b[0;7m")), true);

	tui.handleViewportInput("\x1b[O");
	assert.equal(tui.applySelection(screen).some((l: string) => l.includes("\x1b[0;7m")), false);
	tui.handleViewportInput("\x1b[I");
	assert.equal(tui.applySelection(screen).some((l: string) => l.includes("\x1b[0;7m")), true);
});
