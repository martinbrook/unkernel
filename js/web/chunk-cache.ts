// SPDX-License-Identifier: MIT
// Copyright (C) 2026 martin brook
// HttpBase's chunk cache (HttpBaseOptions.cache) in the origin private file
// system: an image's chunks are files named by their index in a directory
// of their own under kw-http-cache/, named by a hash of the image's URL.
// The directory's "id" file holds the image's identity (size, validator,
// chunk size); a directory of another identity (the image was rebuilt) is
// emptied first. Writes run in the background, a few at a time, and are
// dropped when too many wait; once OPFS fails (no OPFS outside a secure
// context, the quota), the cache answers null and keeps nothing, so reads
// go to the network. navigator.storage.persist() is asked for once, so the
// browser does not evict the cache under storage pressure.

import type { ChunkCache, ChunkCacheId } from "../core/block.ts";

const ROOT = "kw-http-cache";
/** Writes in flight at once, and waiting before more are dropped. */
const WRITERS = 4, QUEUE_MAX = 256;

let persistAsked = false;

async function sha256Hex(s: string): Promise<string> {
	const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
	return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

class OpfsChunkCache implements ChunkCache {
	#dir: FileSystemDirectoryHandle;
	#chunkSize: number;
	#log: (m: string) => void;
	#broken = false;
	#queue: Array<[number, Uint8Array]> = [];
	#writing = 0;

	constructor(dir: FileSystemDirectoryHandle, chunkSize: number, log: (m: string) => void) {
		this.#dir = dir;
		this.#chunkSize = chunkSize;
		this.#log = log;
	}

	#fail(what: string, e: unknown): void {
		if (this.#broken) return;
		this.#broken = true;
		this.#queue = [];
		this.#log(`[host] disk cache: ${what} failed (${(e as Error)?.name ?? ""} ${(e as Error)?.message ?? e}); reading from the network`);
	}

	async get(c: number): Promise<Uint8Array | null> {
		if (this.#broken) return null;
		try {
			const f = await (await this.#dir.getFileHandle(String(c))).getFile();
			if (f.size !== this.#chunkSize) return null;
			return new Uint8Array(await f.arrayBuffer());
		} catch (e) {
			if ((e as Error)?.name !== "NotFoundError") this.#fail("a read", e);
			return null;
		}
	}

	put(c: number, data: Uint8Array): void {
		if (this.#broken || this.#queue.length >= QUEUE_MAX) return;
		this.#queue.push([c, data]);
		this.#pump();
	}

	#pump(): void {
		while (this.#writing < WRITERS && this.#queue.length) {
			const [c, data] = this.#queue.shift()!;
			this.#writing++;
			void this.#write(c, data).finally(() => {
				this.#writing--;
				this.#pump();
			});
		}
	}

	async #write(c: number, data: Uint8Array): Promise<void> {
		if (this.#broken) return;
		// A part-written file has the wrong size, which get() ignores.
		try {
			const w = await (await this.#dir.getFileHandle(String(c), { create: true })).createWritable();
			await w.write(data as Uint8Array<ArrayBuffer>);
			await w.close();
		} catch (e) {
			this.#fail("a write", e);
		}
	}
}

/**
 * An HttpBaseOptions.cache in OPFS, or one that answers null where OPFS is
 * not there or fails to open.
 */
export function opfsChunkCache({ log = (m: string) => console.warn(m) }: { log?: (m: string) => void } = {}): (id: ChunkCacheId) => Promise<ChunkCache | null> {
	return async (id) => {
		const storage = globalThis.navigator?.storage;
		if (!storage?.getDirectory) return null;
		try {
			if (!persistAsked) {
				persistAsked = true;
				void storage.persist?.().catch(() => false);
			}
			const root = await (await storage.getDirectory()).getDirectoryHandle(ROOT, { create: true });
			const name = (await sha256Hex(id.url)).slice(0, 32);
			const want = JSON.stringify({ size: id.size, validator: id.validator, chunkSize: id.chunkSize });
			let dir = await root.getDirectoryHandle(name, { create: true });
			let have = "";
			try {
				have = await (await (await dir.getFileHandle("id")).getFile()).text();
			} catch {}
			if (have !== want) {
				await root.removeEntry(name, { recursive: true });
				dir = await root.getDirectoryHandle(name, { create: true });
				const w = await (await dir.getFileHandle("id", { create: true })).createWritable();
				await w.write(want);
				await w.close();
			}
			return new OpfsChunkCache(dir, id.chunkSize, log);
		} catch (e) {
			log(`[host] disk cache: OPFS unavailable (${(e as Error)?.name ?? ""} ${(e as Error)?.message ?? e}); reading from the network`);
			return null;
		}
	};
}
