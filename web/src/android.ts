// SPDX-License-Identifier: MIT
// Copyright (C) 2026 martin brook
// android.html: the kw_arm64 AOSP build (android/device/kw/kw_arm64) booted
// headless to its console, as test/android/aosp-boot.sh boots it with the
// CLI: the disks in fstab.kw's order (wda system and wdb vendor read-only
// over HTTP, read lazily, strict; wdc userdata), the two ramdisks as one
// initrd, the script's command line, the kernel in a worker on `cpus` CPUs.
// The files come from the dev server's /android/ (vite.config.ts
// serveAndroid(), the directory KW_ANDROID_DIR). userdata is a blank 4 GiB
// disk in IndexedDB (an empty kwsparse template): Android finds it wiped and
// formats it on the first boot (fstab.kw: formattable), and keeps it after.
// The console is a wterm; the stats show what each disk fetched or holds and
// when the shell's prompt first showed. window.android has them, and the
// console's tail, for tests.
// The screen (?gpu=1, the default; ?gpu=0 for none): a virtio-gpu device
// with guest GL (createKernel's gpu and gl), so the guest gets /dev/dri/card0
// and renderD128 with virgl 3D on this page's WebGL2 (.agents/gl.md, The DRM
// path), for Mesa's virgl driver, minigbm and the composer; ?display=WxH
// (720x1280) is the scanout's size. The canvas shows the scanout: a GL
// client's frame from the renderer (gl.gpu.drawFrame()), else the 2D frame.
// Input (attachInput()): the canvas is Android's touchscreen and keyboard.
// A press on it (mouse button or finger) is a touch at that point, through
// kwinput's absolute pointer, which a kernel with INPUT_KWINPUT_TOUCHSCREEN
// offers as "kwinput touchscreen" (BTN_TOUCH, INPUT_PROP_DIRECT). While the
// canvas has focus, keys go to kwinput's keyboard by KeyboardEvent.code;
// the console takes them otherwise.
import "@wterm/dom/src/terminal.css";
import { WTerm } from "@wterm/dom";
import { TERM_OPTIONS } from "./wterms.ts";
import { BTN_LEFT, checkSupport, createKernel, domCodeToLinux, glUrl, kwsparseHeader, resetDataDisk, type DiskState } from "./sdk.ts";
import type { WorkerKernel } from "../../js/core/worker-host.ts";

const CMDLINE = "console=hvc0 rdinit=/init androidboot.hardware=kw androidboot.selinux=permissive androidboot.console=hvc0 printk.devkmsg=on";
/** userdata's IndexedDB store: not the page's data disk (kwdata). */
const USERDATA = { name: "kw-android-userdata", version: "v1", size: 4 * 1024 ** 3 };
/** The console's prompt once Android's console service runs its shell. */
const PROMPT = "console:/ $";

const params = new URLSearchParams(location.search);
const num = (k: string, d: number) => { const v = Number(params.get(k)); return Number.isFinite(v) && v > 0 ? v : d; };
const kernelName = params.get("kernel") ?? "kernel.wasm";
const memoryMiB = num("mem", 1024), cpus = num("cpus", 2);
const gpu = params.get("gpu") !== "0";
const [dispW, dispH] = (/^(\d+)x(\d+)$/.exec(params.get("display") ?? "") ?? [, "720", "1280"]).slice(1).map(Number) as [number, number];
const url = (name: string) => new URL(`/android/${name}`, location.href).href;

const $ = (id: string) => document.getElementById(id)!;
const status = (s: string) => { $("status").textContent = s; };
const log = (m: string) => {
	const el = $("log");
	el.textContent += `${m}\n`;
	el.scrollTop = el.scrollHeight;
	console.log(m);
};

/** What the page knows of the run, for a look in the console or a test. */
const state: { t0: number; shellMs?: number; exited?: string; disks: readonly DiskState[]; vm?: WorkerKernel; output: string; frames: number } = { t0: 0, disks: [], output: "", frames: 0 };
(globalThis as unknown as { android: typeof state }).android = state;

const term = new WTerm($("term"), {
	...TERM_OPTIONS,
	onData: (d) => state.vm?.write(d),
	onBinary: (d) => state.vm?.write(d),
	onResize: (cols, rows) => state.vm?.resize(cols, rows),
});
const termReady = term.init();

const decoder = new TextDecoder();
function onOutput(bytes: Uint8Array) {
	term.write(bytes);
	// The console's tail (64 KiB), to find the prompt across chunks and for tests.
	state.output = (state.output + decoder.decode(bytes, { stream: true })).slice(-65536);
	if (state.shellMs === undefined && state.output.includes(PROMPT)) {
		state.shellMs = Math.round(performance.now() - state.t0);
		status(`shell after ${(state.shellMs / 1000).toFixed(1)} s`);
	}
}

/**
 * The canvas as Android's touchscreen and keyboard: one pointer (the first
 * that goes down) touches at its place on the picture, 0..1 across the
 * canvas's box; keys pressed while the canvas has focus go to the guest.
 * Losing focus releases whatever is held.
 */
function attachInput(vm: WorkerKernel) {
	const c = $("screen") as HTMLCanvasElement;
	let touching: number | undefined;
	const at = (e: PointerEvent) => {
		const r = c.getBoundingClientRect();
		const x = Math.min(1, Math.max(0, (e.clientX - r.left) / r.width));
		const y = Math.min(1, Math.max(0, (e.clientY - r.top) / r.height));
		vm.evdev?.moveTo(x, y);
	};
	c.addEventListener("pointerdown", (e) => {
		c.focus();
		if (touching !== undefined || e.button !== 0) return;
		touching = e.pointerId;
		c.setPointerCapture(e.pointerId);
		at(e);
		vm.evdev?.tabletButton(BTN_LEFT, true);
		e.preventDefault();
	});
	c.addEventListener("pointermove", (e) => {
		if (e.pointerId === touching) at(e);
	});
	const lift = (e: PointerEvent) => {
		if (e.pointerId !== touching) return;
		at(e);
		vm.evdev?.tabletButton(BTN_LEFT, false);
		touching = undefined;
	};
	c.addEventListener("pointerup", lift);
	c.addEventListener("pointercancel", lift);
	c.addEventListener("contextmenu", (e) => e.preventDefault());
	const onKey = (e: KeyboardEvent) => {
		const code = domCodeToLinux(e.code);
		if (code === undefined) return;
		e.preventDefault();
		// Android repeats held keys itself; kwinput has no autorepeat.
		if (!e.repeat) vm.evdev?.key(code, e.type === "keydown");
	};
	c.addEventListener("keydown", onKey);
	c.addEventListener("keyup", onKey);
	c.addEventListener("blur", () => {
		vm.evdev?.releaseAll();
		touching = undefined;
	});
}

/** Paint the scanout into #screen once per animation frame while the kernel runs. */
function paintScreen(vm: WorkerKernel) {
	const c = $("screen") as HTMLCanvasElement;
	c.width = dispW;
	c.height = dispH;
	const ctx = c.getContext("2d")!;
	let image: ImageData | undefined, shown = -1, glForce = true;
	const paint = () => {
		if (state.exited) return;
		const g = vm.gl?.gpu?.drawFrame(ctx, glForce);
		if (g !== undefined && g !== null) {
			if (g) { glForce = false; state.frames++; }
		} else if (vm.frameSeq !== shown) {
			const f = vm.frame();
			if (f) {
				if (c.width !== f.width || c.height !== f.height) { c.width = f.width; c.height = f.height; }
				if (image?.width !== f.width || image.height !== f.height) image = new ImageData(f.width, f.height);
				image.data.set(f.data);
				ctx.putImageData(image, 0, 0);
				shown = vm.frameSeq;
				state.frames++;
			}
		} else vm.requestFrame();
		requestAnimationFrame(paint);
	};
	requestAnimationFrame(paint);
}

const mib = (n: number) => `${(n / 1048576).toFixed(1)} MiB`;
const DISK_NAMES = ["wda system", "wdb vendor", "wdc userdata"];
function showStats() {
	const disks = state.vm?.disks ?? state.disks;
	state.disks = disks;
	const lines = disks.map((d) => {
		const name = (DISK_NAMES[d.index] ?? `disk ${d.index}`).padEnd(13);
		if (d.http) return `${name} ${mib(d.size).padStart(11)}  fetched ${mib(d.http.bytes).padStart(10)} in ${d.http.requests} requests`;
		const blocks = d.storedBlocks ?? d.overlayBlocks ?? 0;
		return `${name} ${mib(d.size).padStart(11)}  written ${mib(blocks * 4096).padStart(10)} (${blocks} blocks${d.persistent ? ", IndexedDB" : ", memory only"}${d.saving ? ", saving" : ""})${d.notice ? `; ${d.notice}` : ""}`;
	});
	const fetched = disks.reduce((n, d) => n + (d.http?.bytes ?? 0), 0);
	const t = state.t0 ? `${((performance.now() - state.t0) / 1000).toFixed(1)} s` : "-";
	const vm = state.vm, gs = vm?.gl?.gpu?.stats;
	if (gpu) lines.push(`screen ${dispW}x${dispH}; ${state.frames} frames shown${gs ? `; virgl ${gs.commands} commands, ${gs.presents} presents, ${gs.errors} errors${gs.lastError ? ` (last: ${gs.lastError})` : ""}` : glUrl ? "; virgl not loaded yet" : "; this build has no virgl renderer"}`);
	lines.unshift(`kernel ${kernelName}, ${memoryMiB} MiB, ${cpus} CPU(s); running ${t}; shell ${state.shellMs === undefined ? "not yet" : `after ${(state.shellMs / 1000).toFixed(1)} s`}; fetched ${mib(fetched)} from the disks`);
	$("stats").textContent = lines.join("\n");
}

async function boot() {
	($("boot") as HTMLButtonElement).disabled = ($("reset") as HTMLButtonElement).disabled = true;
	const support = await checkSupport();
	if (!support.ok) $("warn").textContent = support.problems.join("\n");
	if (!crossOriginIsolated) $("warn").textContent += "\nNot cross-origin isolated: the kernel needs it for more than one CPU.";
	await termReady;
	state.t0 = performance.now();
	status("booting");
	const timer = setInterval(showStats, 1000);
	try {
		const vm = state.vm = await createKernel({
			kernel: url(kernelName),
			initrd: url("initrd.cpio"),
			cmdline: CMDLINE,
			memoryMiB,
			cpus,
			worker: true,
			// gl only for virtio-gpu 3D: Android has no kwbox, so no vtest
			// forwarder to start (it would time out with a warning)
			...(gpu ? { gpu: true, gl: { forwarder: false }, display: { width: dispW, height: dispH } } : {}),
			disks: [
				{ kind: "http", url: url("system.raw"), readOnly: true, prefetch: false },
				{ kind: "http", url: url("vendor.raw"), readOnly: true, prefetch: false },
				{ kind: "data", template: kwsparseHeader(USERDATA.size, 4096, []), name: USERDATA.name, version: USERDATA.version, size: USERDATA.size },
			],
			consoleSize: { cols: term.cols, rows: term.rows },
			onOutput,
			log,
			onDiskError: (i, e) => log(`disk ${i}: ${(e as Error)?.message ?? e}`),
		});
		if (gpu) {
			paintScreen(vm);
			attachInput(vm);
		}
		const r = await vm.exited;
		state.exited = r.reason;
		status(`exited: ${r.reason}`);
	} catch (e) {
		state.exited = (e as Error)?.message ?? String(e);
		status(`failed: ${state.exited}`);
		log(String((e as Error)?.stack ?? e));
	} finally {
		clearInterval(timer);
		showStats();
		($("boot") as HTMLButtonElement).disabled = ($("reset") as HTMLButtonElement).disabled = false;
	}
}

$("boot").addEventListener("click", () => void boot());
$("reset").addEventListener("click", () => {
	void resetDataDisk({ name: USERDATA.name, version: USERDATA.version }).then(() => log("userdata reset: the next boot formats it again"), (e: unknown) => log(`reset failed: ${e}`));
});
if (params.has("boot")) void boot();
