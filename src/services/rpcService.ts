import type { PostgrestError } from "@supabase/supabase-js";
import { describeRpcError } from "../utils/supabaseErrors";

export interface RpcFailure {
  ok: false;
  message: string;
  code?: string;
  details?: Record<string, unknown>;
}

export type ParsedRpc<T> = { ok: true; data: T } | RpcFailure;

export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

/**
 * Mengurai respons RPC terstruktur `{ok:true,data}` / `{ok:false,error}`.
 * Pesan galat dari server dipertahankan lebih dulu (mis. pesan PIN/kas),
 * sedangkan `describeRpcError` menjadi cadangan untuk kode fondasi.
 */
export function parseRpcResponse<T>(
  data: unknown,
  error: PostgrestError | null | { code?: string; message?: string } | null,
  fallback: string,
): ParsedRpc<T> {
  if (error) {
    const mapped = describeRpcError(error as PostgrestError);
    return {
      ok: false,
      message: mapped?.message ?? fallback,
      code: error.code ?? undefined,
    };
  }

  if (!isRecord(data) || typeof data.ok !== "boolean") {
    return { ok: false, message: "Format respons RPC tidak valid." };
  }

  if (data.ok === true) {
    return { ok: true, data: data.data as T };
  }

  const nested = isRecord(data.error) ? data.error : {};
  const code =
    typeof nested.code === "string"
      ? nested.code
      : typeof data.code === "string"
        ? data.code
        : undefined;
  const rawMessage =
    typeof nested.message === "string"
      ? nested.message
      : typeof data.message === "string"
        ? data.message
        : "";
  const mapped = code
    ? describeRpcError({ code, message: rawMessage } as PostgrestError)
    : null;
  const details: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(nested)) {
    if (key !== "code" && key !== "message") details[key] = value;
  }
  for (const [key, value] of Object.entries(data)) {
    if (key !== "ok" && key !== "error" && key !== "code" && key !== "message") {
      details[key] = value;
    }
  }

  return {
    ok: false,
    message: rawMessage || mapped?.message || fallback,
    code,
    details: Object.keys(details).length > 0 ? details : undefined,
  };
}

export class RpcFormatError extends Error {
  constructor(field: string) {
    super(`Format ${field} dari server tidak valid.`);
    this.name = "RpcFormatError";
  }
}

export function asRecord(
  value: unknown,
  field: string,
): Record<string, unknown> {
  if (!isRecord(value)) throw new RpcFormatError(field);
  return value;
}

export function reqString(
  record: Record<string, unknown>,
  key: string,
): string {
  const value = record[key];
  if (typeof value !== "string") throw new RpcFormatError(key);
  return value;
}

export function optString(
  record: Record<string, unknown>,
  key: string,
): string | null {
  const value = record[key];
  if (value === null || value === undefined) return null;
  if (typeof value !== "string") throw new RpcFormatError(key);
  return value;
}

export function moneyText(value: unknown, field: string): string | null {
  if (value === null || value === undefined) return null;
  if (typeof value === "number") {
    if (!Number.isSafeInteger(value)) throw new RpcFormatError(field);
    return String(value);
  }
  if (typeof value === "string" && /^-?\d+$/.test(value.trim())) {
    return value.trim().replace(/^(-?)0+(?=\d)/, "$1");
  }
  throw new RpcFormatError(field);
}

export function reqMoney(
  record: Record<string, unknown>,
  key: string,
): string {
  const value = moneyText(record[key], key);
  if (value === null) throw new RpcFormatError(key);
  return value;
}

export function optMoney(
  record: Record<string, unknown>,
  key: string,
): string | null {
  return moneyText(record[key], key);
}

export function reqCount(
  record: Record<string, unknown>,
  key: string,
): number {
  const value = record[key];
  if (typeof value === "number" && Number.isSafeInteger(value) && value >= 0) {
    return value;
  }
  if (typeof value === "string" && /^\d+$/.test(value.trim())) {
    const parsed = Number(value.trim());
    if (Number.isSafeInteger(parsed)) return parsed;
  }
  throw new RpcFormatError(key);
}

export function reqBoolean(
  record: Record<string, unknown>,
  key: string,
): boolean {
  const value = record[key];
  if (typeof value !== "boolean") throw new RpcFormatError(key);
  return value;
}

export function reqArray(
  record: Record<string, unknown>,
  key: string,
): unknown[] {
  const value = record[key];
  if (!Array.isArray(value)) throw new RpcFormatError(key);
  return value;
}

export function reqUuidLike(
  record: Record<string, unknown>,
  key: string,
): string {
  return reqString(record, key);
}
