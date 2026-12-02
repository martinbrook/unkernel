// SPDX-License-Identifier: MIT
// Copyright (C) 2026 martin brook
// The dev server's side of android.html's host link: adb and the console
// for the machine that runs the dev server, while the kernel runs in a
// browser that may be on another machine. The page opens a WebSocket to
// /android/link when it boots; the newest page wins (an older link is
// closed with 4000 and does not come back). Over the link the page sends
// its console (hvc0) as binary messages, which go to console.log in
// KW_ANDROID_DIR (truncated by a link that starts a boot, appended to by
// one that resumes after a dev server restart), and its stats block as
// {"t":"stats","text":...}, which replaces stats.txt there; the server asks it
// for adb connections: each TCP connection to 127.0.0.1:<ADB_PORT> (5555
// by default, KW_ADB_PORT; 0 for none) gets an id the server sends as
// {"t":"adb","id":N}, and the page opens /android/adb?id=N and pipes it to
// the guest's vsock port 5555, where adbd listens (init.kw.rc). So
// `adb connect 127.0.0.1:5555` on the dev server's machine reaches the
// guest. The WebSockets are RFC 6455 with nothing more than this needs
// (no extensions, no fragmented messages from the page).
import { createHash } from "node:crypto";
import { createWriteStream, writeFile, type WriteStream } from "node:fs";
import type { IncomingMessage, Server } from "node:http";
import { createServer, type Socket } from "node:net";
import path from "node:path";
import type { Duplex } from "node:stream";

const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
/** How long a TCP connection waits for the page's /android/adb socket. */
const PAIR_TIMEOUT_MS = 10_000;

/** One server side WebSocket: messages in, frames out. */
class Ws {
	#buf: Buffer = Buffer.alloc(0);
	#closed = false;
	onMessage: (data: Buffer, text: boolean) => void = () => {};
	onClose: () => void = () => {};

	readonly socket: Duplex;

	constructor(socket: Duplex) {
		this.socket = socket;
		socket.on("data", (d: Buffer) => this.#receive(d));
		socket.on("close", () => this.#gone());
		socket.on("error", () => this.#gone());
	}

	#gone() {
		if (this.#closed) return;
		this.#closed = true;
		this.onClose();
	}

	#receive(d: Buffer) {
		this.#buf = this.#buf.length ? Buffer.concat([this.#buf, d]) : d;
		for (;;) {
			const b = this.#buf;
			if (b.length < 2) return;
			const op = b[0]! & 0x0f, masked = b[1]! & 0x80;
			let len = b[1]! & 0x7f, at = 2;
			if (len === 126) {
				if (b.length < 4) return;
				len = b.readUInt16BE(2);
				at = 4;
			} else if (len === 127) {
				if (b.length < 10) return;
				len = Number(b.readBigUInt64BE(2));
				at = 10;
			}
			const end = at + (masked ? 4 : 0) + len;
			if (b.length < end) return;
			const payload = Buffer.from(b.subarray(end - len, end));
			if (masked) {
				const mask = b.subarray(at, at + 4);
				for (let i = 0; i < len; i++) payload[i]! ^= mask[i & 3]!;
			}
			this.#buf = b.subarray(end);
			if (op === 0x8) return this.close();
			if (op === 0x9) this.#frame(0xa, payload);
			else if (op === 0x1 || op === 0x2) this.onMessage(payload, op === 0x1);
		}
	}

	#frame(op: number, payload: Buffer): boolean {
		if (this.#closed) return false;
		const n = payload.length;
		const head = n < 126 ? Buffer.from([0x80 | op, n]) : n < 65536 ? Buffer.alloc(4) : Buffer.alloc(10);
		if (n >= 126) {
			head[0] = 0x80 | op;
			if (n < 65536) { head[1] = 126; head.writeUInt16BE(n, 2); } else { head[1] = 127; head.writeBigUInt64BE(BigInt(n), 2); }
		}
		this.socket.write(head);
		return this.socket.write(payload);
	}

	/** Send binary; false when the socket's buffer is full (wait for its "drain"). */
	send(data: Buffer): boolean {
		return this.#frame(0x2, data);
	}

	sendText(s: string) {
		this.#frame(0x1, Buffer.from(s));
	}

	close(code = 1000) {
		if (this.#closed) return;
		const p = Buffer.alloc(2);
		p.writeUInt16BE(code);
		this.#frame(0x8, p);
		this.socket.end();
		this.#gone();
	}
}

function accept(req: IncomingMessage, socket: Duplex): Ws | null {
	const key = req.headers["sec-websocket-key"];
	if (typeof key !== "string") {
		socket.destroy();
		return null;
	}
	const acceptKey = createHash("sha1").update(key + WS_GUID).digest("base64");
	socket.write(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${acceptKey}\r\n\r\n`);
	(socket as Socket).setNoDelay?.(true);
	return new Ws(socket);
}

/** Pipe one way with backpressure: pause `from` while `write` says the other side is full. */
function pipeWs(ws: Ws, tcp: Socket) {
	ws.onMessage = (d) => {
		if (!tcp.write(d)) {
			ws.socket.pause();
			tcp.once("drain", () => ws.socket.resume());
		}
	};
	tcp.on("data", (d: Buffer) => {
		if (!ws.send(d)) {
			tcp.pause();
			ws.socket.once("drain", () => tcp.resume());
		}
	});
	ws.onClose = () => tcp.destroy();
	tcp.on("close", () => ws.close());
	tcp.on("error", () => ws.close());
	tcp.resume();
}

/**
 * The link's state, kept on globalThis: Vite restarts the dev server (a new
 * http server, this module loaded again) when its config changes, and the
 * adb port, the page's link and the console log stay with the process.
 */
interface LinkState {
	link: Ws | null;
	consoleLog: WriteStream | null;
	nextId: number;
	pending: Map<number, Socket>;
	log: (m: string) => void;
	/** The http server whose upgrades this serves (the newest), and its listener. */
	http?: Server;
	onUpgrade?: (req: IncomingMessage, socket: Duplex) => void;
}
const STATE_KEY = Symbol.for("kw.android.link");

function linkState(log: (m: string) => void): LinkState {
	const g = globalThis as unknown as Record<symbol, LinkState | undefined>;
	const old = g[STATE_KEY];
	if (old) {
		old.log = log;
		return old;
	}
	const st: LinkState = g[STATE_KEY] = { link: null, consoleLog: null, nextId: 1, pending: new Map(), log };
	const port = Number(process.env.KW_ADB_PORT ?? 5555);
	if (!port) return st;
	const tcp = createServer({ pauseOnConnect: true }, (sock) => {
		if (!st.link) {
			sock.destroy();
			return;
		}
		const id = st.nextId++;
		st.pending.set(id, sock);
		sock.on("close", () => st.pending.delete(id));
		setTimeout(() => {
			if (st.pending.delete(id)) sock.destroy();
		}, PAIR_TIMEOUT_MS);
		st.link.sendText(JSON.stringify({ t: "adb", id }));
	});
	tcp.on("error", (e) => st.log(`[android] adb on 127.0.0.1:${port}: ${(e as Error).message}`));
	tcp.listen(port, "127.0.0.1", () => st.log(`[android] adb: 127.0.0.1:${port} goes to the newest android.html's guest`));
	tcp.unref();
	return st;
}

/**
 * Serve /android/link and /android/adb on `http` (the dev server), and
 * adb on 127.0.0.1:<KW_ADB_PORT>, once per process. Logs with `log`.
 */
export function attachAndroidLink(http: Server, log: (m: string) => void) {
	const dir = process.env.KW_ANDROID_DIR;
	const st = linkState(log);
	if (st.http && st.onUpgrade) st.http.off("upgrade", st.onUpgrade);
	st.http = http;
	st.onUpgrade = (req, socket) => {
		const u = new URL(req.url ?? "/", "http://x");
		if (u.pathname === "/android/link") {
			const ws = accept(req, socket);
			if (!ws) return;
			st.link?.close(4000);
			st.link = ws;
			st.consoleLog?.end();
			const resume = u.searchParams.has("resume");
			const out = st.consoleLog = dir ? createWriteStream(path.join(dir, "console.log"), { flags: resume ? "a" : "w" }) : null;
			st.log(`[android] link from ${req.socket.remoteAddress}${resume ? " (resumed)" : ""}`);
			ws.onMessage = (d, text) => {
				if (!text) return void out?.write(d);
				const m = JSON.parse(d.toString()) as { t: string; text?: string };
				if (m.t === "stats" && dir && st.link === ws) writeFile(path.join(dir, "stats.txt"), `${m.text}\n`, () => {});
			};
			ws.onClose = () => {
				if (st.link === ws) st.link = null;
				out?.end();
				if (st.consoleLog === out) st.consoleLog = null;
			};
		} else if (u.pathname === "/android/adb") {
			const id = Number(u.searchParams.get("id"));
			const sock = st.pending.get(id);
			if (!sock) return void socket.destroy();
			st.pending.delete(id);
			const ws = accept(req, socket);
			if (ws) pipeWs(ws, sock);
			else sock.destroy();
		}
	};
	http.on("upgrade", st.onUpgrade);
}
