export function errorMessage(error: unknown, fallback: string): string {
  if (error instanceof Error && error.message.trim() !== "") {
    return error.message;
  }
  return fallback;
}

export function isPositiveMoney(value: string | null | undefined): boolean {
  return Boolean(value && /^\d+$/.test(value) && BigInt(value) > 0n);
}

export function methodLabel(method: string): string {
  if (method === "CASH") return "Tunai";
  if (method === "TRANSFER") return "Transfer";
  if (method === "QRIS") return "QRIS";
  if (method === "CREDIT") return "Kredit";
  return method;
}

export function conditionLabel(condition: string): string {
  if (condition === "SELLABLE") return "Layak jual";
  if (condition === "UNSELLABLE") return "Tidak layak jual (rusak)";
  return condition;
}

export function reasonLength(value: string): number {
  return Array.from(value.trim()).length;
}

export const REASON_ERROR =
  "Alasan retur wajib diisi minimal 3 karakter dan maksimal 500 karakter.";

export const SALES_TXT_REASON_ERROR =
  "Alasan pembatalan wajib diisi minimal 3 karakter dan maksimal 500 karakter.";

export interface ParsedQuantity {
  valid: boolean;
  /** Kuantitas kanonik bertitik desimal (mis. "1.5"), kosong bila tidak valid. */
  text: string;
}

/**
 * Uraian ketikan kuantitas: koma diterima sebagai pemisah desimal, maksimal
 * tiga angka desimal, harus > 0.
 */
export function parseQuantityInput(raw: string): ParsedQuantity {
  const trimmed = raw.trim().replace(",", ".");
  if (trimmed === "") return { valid: false, text: "" };
  if (!/^\d+(?:\.\d+)?$/.test(trimmed)) return { valid: false, text: "" };
  const [wholeRaw, fractionRaw = ""] = trimmed.split(".");
  if (fractionRaw.length > 3) return { valid: false, text: "" };
  const whole = wholeRaw.replace(/^0+(?=\d)/, "");
  const fraction = fractionRaw.replace(/0+$/, "");
  const text = fraction ? `${whole}.${fraction}` : whole;
  if (BigInt(whole) === 0n && fraction === "") return { valid: false, text: "" };
  return { valid: true, text };
}

function scaledDecimal(text: string): bigint {
  const scale = 6;
  const [whole, fraction = ""] = text.split(".");
  const padded = (fraction + "0".repeat(scale)).slice(0, scale);
  return BigInt(whole) * 10n ** BigInt(scale) + BigInt(padded);
}

/** Bandingkan dua bilangan desimal non-negatif berbentuk teks. */
export function compareDecimal(a: string, b: string): number {
  const left = scaledDecimal(a);
  const right = scaledDecimal(b);
  if (left === right) return 0;
  return left < right ? -1 : 1;
}
