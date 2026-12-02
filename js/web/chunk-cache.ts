// SPDX-License-Identifier: MIT
// Copyright (C) 2026 martin brook
// HttpBase's chunk cache (HttpBaseOptions.cache) in the origin private file
// system. Each image has a directory under kw-http-cache/, named by a hash
// of its URL, holding three files: "id" (the image's size, validator and
// chunk size; a directory of another identity, a rebuilt image, is emptied
// first), "data" (chunk c at c * chunkSize, a sparse copy of the image) and
// "map" (a bit per chunk: present). data and map are opened with
// synchronous access handles, so a hit is one read() and a miss is a bit
// test with no OPFS call at all; those exist only in dedicated workers
// (the kernel worker, where the disks are read), and elsewhere, or when
// another tab holds the handles, there is no cache and reads go to the
// network. Chunks are written after the read that fetched them has its
// data, in batches: the batch's data is flushed before its map bits, so a
// bit never stands for a chunk that is not on disk. Once OPFS fails (the
// quota), the cache answers null and keeps nothing. navigator.storage
// .persist() is asked for once, so the browser does not evict the cache
// under storage pressure.

import type { ChunkCache, ChunkCacheId } from "../core/block.ts";

const ROOT = "kw-http-cache";
/** Chunks written per batch (then flushed), and waiting before more are dropped. */
const BATCH = 16, QUEUE_MAX = 512;

/** The synchronous access handle's surface used here (dedicated workers only; not in TypeScript's DOM lib). */
interface SyncHandle {
	read(buf: Uint8Array, opts: { at: number }): number;
	write(buf: Uint8Array, opts: { at: number }): number;
	getSize(): number;
	flush(): void;
	close(): void;
}
type SyncFile = FileSystemFileHandle & { createSyncAccessHandle?: () => Promise<SyncHandle> };

let persistAsked = false;

async function sha256Hex(s: string): Promise<string> {
	const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
	return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

class OpfsChunkCache implements ChunkCache {
	#data: SyncHandle;
	#map: SyncHandle;
	#bits: Uint8Array;
	#chunkSize: number;
	#log: (m: string) => void;
	#broken = false;
	#queue: Array<[number, Uint8Array]> = [];
	#scheduled = false;

	constructor(data: SyncHandle, map: SyncHandle, bits: Uint8Array, chunkSize: number, log: (m: string) => void) {
		this.#data = data;
		this.#map = map;
		this.#bits = bits;
		this.#chunkSize = chunkSize;
		this.#log = log;
	}

	#fail(what: string, e: unknown): void {
		if (this.#broken) return;
		this.#broken = true;
		this.#queue = [];
		this.#log(`[host] disk cache: ${what} failed (${(e as Error)?.name ?? ""} ${(e as Error)?.message ?? e}); reading from the network`);
	}

	has(c: number): boolean {
		return !this.#broken && ((this.#bits[c >> 3] ?? 0) & (1 << (c & 7))) !== 0;
	}

	get(c: number): Promise<Uint8Array | null> {
		if (!this.has(c)) return Promise.resolve(null);
		try {
			const buf = new Uint8Array(this.#chunkSize);
			const n = this.#data.read(buf, { at: c * this.#chunkSize });
			return Promise.resolve(n === this.#chunkSize ? buf : null);
		} catch (e) {
			this.#fail("a read", e);
			return Promise.resolve(null);
		}
	}

	put(c: number, data: Uint8Array): void {
		if (this.#broken || this.has(c) || this.#queue.length >= QUEUE_MAX) return;
		this.#queue.push([c, data]);
		if (this.#scheduled) return;
		this.#scheduled = true;
		setTimeout(() => this.#drain(), 0);
	}

	/** Write a batch: its data, a flush, then its map bits; again later while more wait. */
	#drain(): void {
		this.#scheduled = false;
		if (this.#broken) return;
		const batch = this.#queue.splice(0, BATCH);
		try {
			for (const [c, data] of batch) this.#data.write(data, { at: c * this.#chunkSize });
			this.#data.flush();
			const bytes = new Set<number>();
			for (const [c] of batch) {
				this.#bits[c >> 3]! |= 1 << (c & 7);
				bytes.add(c >> 3);
			}
			for (const i of bytes) this.#map.write(this.#bits.subarray(i, i + 1), { at: i });
			this.#map.flush();
		} catch (e) {
			this.#fail("a write", e);
			return;
		}
		if (this.#queue.length) {
			this.#scheduled = true;
			setTimeout(() => this.#drain(), 0);
		}
	}
}

/**
 * An HttpBaseOptions.cache in OPFS, or one that answers null where OPFS's
 * synchronous handles are not there or cannot be had.
 */
export function opfsChunkCache({ log = (m: string) => console.warn(m) }: { log?: (m: string) => void } = {}): (id: ChunkCacheId) => Promise<ChunkCache | null> {
	return async (id) => {
		const storage = globalThis.navigator?.storage;
		if (!storage?.getDirectory) return null;
		const opened: SyncHandle[] = [];
		try {
			if (!persistAsked) {
				persistAsked = true;
				void storage.persist?.().catch(() => false);
			}
			const root = await (await storage.getDirectory()).getDirectoryHandle(ROOT, { create: true });
			const name = (await sha256Hex(id.url)).slice(0, 32);
			const want = JSON.stringify({ size: id.size, validator: id.validator, chunkSize: id.chunkSize, layout: 2 });
			let dir = await root.getDirectoryHandle(name, { create: true });
			let have = "";
			try {
				have = await (await (await dir.getFileHandle("id")).getFile()).text();
			} catch {}
			if (have !== want) {
				await root.removeEntry(name, { recursive: true });
				dir = await root.getDirectoryHandle(name, { create: true });
			}
			const sync = async (file: string) => {
				const h = (await dir.getFileHandle(file, { create: true })) as SyncFile;
				if (!h.createSyncAccessHandle) throw new Error("no synchronous access handles here (not a dedicated worker)");
				const s = await h.createSyncAccessHandle();
				opened.push(s);
				return s;
			};
			const data = await sync("data");
			const map = await sync("map");
			const bits = new Uint8Array(Math.ceil(Math.ceil(id.size / id.chunkSize) / 8));
			if (have === want) map.read(bits, { at: 0 });
			else {
				map.write(bits, { at: 0 });
				map.flush();
				const w = await (await dir.getFileHandle("id", { create: true })).createWritable();
				await w.write(want);
				await w.close();
			}
			return new OpfsChunkCache(data, map, bits, id.chunkSize, log);
		} catch (e) {
			for (const s of opened) try { s.close(); } catch {}
			log(`[host] disk cache: not used (${(e as Error)?.name ?? ""} ${(e as Error)?.message ?? e}); reading from the network`);
			return null;
		}
	};
}
