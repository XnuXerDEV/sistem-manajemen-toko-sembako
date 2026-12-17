import { useRef } from "react";

export function newIdempotencyKey(): string {
  return crypto.randomUUID();
}

export interface PayloadBoundKey {
  /**
   * Kembalikan kunci idempotensi untuk isi permintaan ini. Kunci yang sama
   * dipakai ulang hanya bila signature isi permintaan tidak berubah.
   */
  get(payload: unknown): string;
  /** Panggil setelah RPC sukses agar aksi berikutnya memakai kunci baru. */
  reset(): void;
}

function normalizePayload(value: unknown): unknown {
  if (typeof value === "bigint") return value.toString();
  if (Array.isArray(value)) return value.map(normalizePayload);
  if (value !== null && typeof value === "object") {
    const source = value as Record<string, unknown>;
    const result: Record<string, unknown> = {};
    for (const key of Object.keys(source).sort()) {
      result[key] = normalizePayload(source[key]);
    }
    return result;
  }
  return value;
}

/**
 * Signature stabil dari payload RPC: urutan kunci objek tidak memengaruhi
 * hasil, tetapi perubahan satu nilai (termasuk approval_id) mengubahnya.
 */
export function payloadSignature(payload: unknown): string {
  return JSON.stringify(normalizePayload(payload));
}

/**
 * Kunci idempotensi yang terikat pada isi permintaan. Server mengikat kunci
 * ke hash payload, jadi kunci yang sama dengan isi berbeda akan ditolak
 * IDE01. Helper ini membuat kunci baru setiap kali signature berubah.
 */
export function createPayloadBoundKey(
  createKey: () => string = newIdempotencyKey,
): PayloadBoundKey {
  let signature: string | null = null;
  let key: string | null = null;

  return {
    get(payload) {
      const next = payloadSignature(payload);
      if (key === null || signature !== next) {
        signature = next;
        key = createKey();
      }
      return key;
    },
    reset() {
      signature = null;
      key = null;
    },
  };
}

/** Versi hook: satu instance stabil per komponen, hanya di memori. */
export function usePayloadIdempotencyKey(): PayloadBoundKey {
  const ref = useRef<PayloadBoundKey | null>(null);
  if (ref.current === null) {
    ref.current = createPayloadBoundKey();
  }
  return ref.current;
}
