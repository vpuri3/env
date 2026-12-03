/**
 * render: `/render [--watch|--unwatch|--unwatch-all|--status|--list-watches] FILE...` and an agent
 * tool `render` that open images/PDFs in Preview on the user's Mac, via bin/render (queue on shared
 * $HOME; the Mac's render-watch pulls it). bin/render is found via the realpath of this file
 * (`<repo>/bin/render`; pi/extensions is symlinked), else `render` on PATH; RENDER_BIN overrides.
 * Run with execFile (no shell), flags first, cwd = session cwd.
 */

import { execFile } from "node:child_process";
import { existsSync, readdirSync, realpathSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const FLAGS = ["--watch", "--unwatch", "--unwatch-all", "--status", "--list-watches"];

export const RENDER_EXTS = new Set(["png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff", "webp", "heic", "svg", "pdf", "eps"]);

/** True when `path` has an image/PDF extension supported by bin/render. */
export function isRenderable(path: string): boolean {
	const dot = path.lastIndexOf(".");
	const slash = Math.max(path.lastIndexOf("/"), path.lastIndexOf("\\"));
	if (dot <= slash + 1) return false;
	return RENDER_EXTS.has(path.slice(dot + 1).toLowerCase());
}

export function renderBin(env: NodeJS.ProcessEnv = process.env): string {
	if (env.RENDER_BIN) return env.RENDER_BIN;
	try {
		const real = realpathSync(fileURLToPath(import.meta.url));
		const p = join(dirname(real), "..", "..", "bin", "render");
		if (existsSync(p)) return p;
	} catch { /* fall through */ }
	return "render";
}

/** Split a command line into args (whitespace; single/double quotes and backslash escapes). */
export function splitArgs(s: string): string[] {
	const out: string[] = [];
	let cur = "", has = false, q = "";
	for (let i = 0; i < s.length; i++) {
		const c = s[i];
		if (q) {
			if (c === q) q = "";
			else if (c === "\\" && q === '"' && i + 1 < s.length) cur += s[++i];
			else cur += c;
		} else if (c === '"' || c === "'") { q = c; has = true; }
		else if (c === "\\" && i + 1 < s.length) { cur += s[++i]; has = true; }
		else if (/\s/.test(c)) { if (has || cur) out.push(cur); cur = ""; has = false; }
		else cur += c;
	}
	if (has || cur) out.push(cur);
	return out;
}

/** Flags stay as-is; everything else resolves against cwd. */
export function buildArgs(args: string[], cwd: string): string[] {
	return args.map((a) => (a.startsWith("-") ? a : resolve(cwd, a)));
}

export interface RunResult { code: number; text: string }

export function runRender(args: string[], cwd: string, env: NodeJS.ProcessEnv = process.env): Promise<RunResult> {
	return new Promise((res) => {
		execFile(renderBin(env), args, { cwd, env, timeout: 30_000, maxBuffer: 1 << 20 }, (err, stdout, stderr) => {
			const text = `${stdout ?? ""}${stderr ?? ""}`.trim();
			if (!err) return res({ code: 0, text });
			const code = typeof (err as any).code === "number" ? (err as any).code : 1;
			res({ code, text: text || (err as Error).message });
		});
	});
}

export function completePath(prefix: string, cwd: string): { value: string; label: string }[] | null {
	const tok = prefix.slice(prefix.lastIndexOf(" ") + 1);
	const head = prefix.slice(0, prefix.length - tok.length);
	if (tok.startsWith("-") || (tok === "" && prefix.trim() === "")) {
		const f = FLAGS.filter((x) => x.startsWith(tok)).map((x) => ({ value: head + x, label: x }));
		if (f.length || tok.startsWith("-")) return f.length ? f : null;
	}
	const slash = tok.lastIndexOf("/");
	const dirPart = slash >= 0 ? tok.slice(0, slash + 1) : "";
	const base = tok.slice(slash + 1);
	try {
		const items = readdirSync(resolve(cwd, dirPart || "."), { withFileTypes: true })
			.filter((d) => d.name.startsWith(base) && (base.startsWith(".") || !d.name.startsWith(".")))
			.map((d) => {
				const l = dirPart + d.name + (d.isDirectory() ? "/" : "");
				return { value: head + l, label: l };
			});
		return items.length ? items : null;
	} catch { return null; }
}

export default function (pi: ExtensionAPI) {
	pi.registerCommand("render", {
		description: "Open image/PDF files in Preview on the Mac: /render [--watch|--unwatch|--unwatch-all|--status] FILE...",
		getArgumentCompletions: (prefix: string) => completePath(prefix, process.cwd()),
		handler: async (args, ctx) => {
			const parts = splitArgs(args || "");
			if (!parts.length) { ctx.ui.notify("usage: /render [--watch|--unwatch|--unwatch-all|--status] FILE...", "warning"); return; }
			const r = await runRender(buildArgs(parts, ctx.cwd), ctx.cwd);
			ctx.ui.notify(r.text || (r.code ? `render failed (exit ${r.code})` : "render: ok"), r.code ? "error" : "info");
		},
	});

	pi.registerTool({
		name: "render",
		label: "Render",
		description:
			"Show images or PDFs to the user by opening them in Preview on the user's Mac. Use it to display plots, figures, " +
			"screenshots, or papers you created or were asked about. Accepts png, jpg, jpeg, gif, bmp, tif, tiff, webp, heic, svg, pdf, eps. " +
			"Set watch=true to re-send the file whenever it changes (e.g. a plot regenerated by a running job).",
		promptSnippet: "Open images/PDFs (plots, figures, papers) in Preview on the user's Mac",
		// plain JSON Schema (what typebox emits); keeps the file importable in node without typebox
		parameters: {
			type: "object",
			properties: {
				paths: { type: "array", items: { type: "string" }, description: "Files to open; relative paths resolve against the session cwd" },
				watch: { type: "boolean", description: "Re-send whenever the file changes" },
			},
			required: ["paths"],
		} as any,
		async execute(_id, params: { paths: string[]; watch?: boolean }, _signal, _onUpdate, ctx) {
			if (!params.paths?.length) throw new Error("render: no paths given");
			const args = [...(params.watch ? ["--watch"] : []), ...params.paths.map((p) => resolve(ctx.cwd, p))];
			// a path starting with "-" is resolved to absolute above, so it can't be taken for a flag
			const r = await runRender(args, ctx.cwd);
			if (r.code) throw new Error(r.text || `render failed (exit ${r.code})`);
			return { content: [{ type: "text", text: r.text || "render: ok" }], details: { code: r.code } };
		},
	});
}
