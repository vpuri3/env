import { test } from "node:test";
import assert from "node:assert/strict";
import { chmodSync, mkdtempSync, mkdirSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import ext, { buildArgs, completePath, isRenderable, splitArgs } from "../../pi/extensions/render.ts";

const t = mkdtempSync(join(tmpdir(), "rx-"));
const fake = join(t, "fake");
writeFileSync(fake, '#!/bin/sh\necho "cwd=$PWD"\nfor a; do echo "arg=$a"; done\ncase "$1" in --fail|*/fail.png) echo bad >&2; exit 2;; esac; [ 0 = 1 ] && { echo bad >&2; exit 2; }\nexit 0\n');
chmodSync(fake, 0o755);
process.env.RENDER_BIN = fake;

function load() {
	const cmds: any = {}, tools: any = {};
	ext({ registerCommand: (n: string, o: any) => (cmds[n] = o), registerTool: (o: any) => (tools[o.name] = o) } as any);
	return { cmds, tools };
}

test("splitArgs and buildArgs", () => {
	assert.deepEqual(splitArgs(`--watch 'a b.png'  c\\ d.pdf "e.png"`), ["--watch", "a b.png", "c d.pdf", "e.png"]);
	assert.deepEqual(buildArgs(["--watch", "x.png"], "/w"), ["--watch", "/w/x.png"]);
});

test("command notifies output; errors use error level", async () => {
	const { cmds } = load();
	const notes: any[] = [];
	const ctx = { cwd: t, ui: { notify: (m: string, l: string) => notes.push([m, l]) } };
	await cmds.render.handler("--watch 'a b.png'", ctx);
	assert.equal(notes[0][1], "info");
	assert.match(notes[0][0], /arg=--watch\narg=.*\/a b\.png/);
	assert.match(notes[0][0], new RegExp("cwd=.*" + t.split("/").pop()));
	await cmds.render.handler("--fail", ctx);
	assert.equal(notes[1][1], "error");
	assert.match(notes[1][0], /bad/);
});

test("tool returns text, throws on nonzero", async () => {
	const { tools } = load();
	const ctx = { cwd: t };
	const r = await tools.render.execute("id", { paths: ["p.png"], watch: true }, undefined, undefined, ctx);
	assert.match(r.content[0].text, /arg=--watch\narg=.*\/p\.png/);
	await assert.rejects(tools.render.execute("id", { paths: ["fail.png"] }, undefined, undefined, ctx), /./);
	await assert.rejects(tools.render.execute("id", { paths: [] }, undefined, undefined, ctx), /no paths/);
});

test("completions", () => {
	mkdirSync(join(t, "figs"));
	writeFileSync(join(t, "figs", "a.png"), "");
	assert.deepEqual(completePath("--wa", t)?.map((x) => x.value), ["--watch"]);
	assert.deepEqual(completePath("--watch fi", t)?.map((x) => x.value), ["--watch figs/"]);
	assert.deepEqual(completePath("figs/", t)?.map((x) => x.value), ["figs/a.png"]);
	assert.equal(completePath("zzz", t), null);
});

test("isRenderable matches image and pdf extensions case-insensitively", () => {
	assert.equal(isRenderable("/a/b/plot.png"), true);
	assert.equal(isRenderable("/a/b/paper.PDF"), true);
	assert.equal(isRenderable("fig.jpeg"), true);
	assert.equal(isRenderable("/a/b/main.ts"), false);
	assert.equal(isRenderable("/a/b/.png"), false);
	assert.equal(isRenderable("/a/b/png"), false);
});
