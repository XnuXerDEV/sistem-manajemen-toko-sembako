/**
 * Helper tanggal untuk tampilan DD-MM-YYYY <-> ISO YYYY-MM-DD.
 * Semua fungsi murni dan memvalidasi tanggal kalender nyata
 * (termasuk tahun kabisat) dengan rentang tahun 1900-2100.
 */

const MIN_YEAR = 1900;
const MAX_YEAR = 2100;

function isRealDate(year: number, month: number, day: number): boolean {
  if (year < MIN_YEAR || year > MAX_YEAR) return false;
  if (month < 1 || month > 12 || day < 1 || day > 31) return false;
  const date = new Date(Date.UTC(year, month - 1, day));
  return (
    date.getUTCFullYear() === year &&
    date.getUTCMonth() === month - 1 &&
    date.getUTCDate() === day
  );
}

function pad2(value: number): string {
  return String(value).padStart(2, "0");
}

/** ISO `YYYY-MM-DD` -> tampil `DD-MM-YYYY`. Kosong/tidak valid -> "". */
export function isoToDisplayDate(iso: string | null | undefined): string {
  if (!iso) return "";
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(iso.trim());
  if (!match) return "";
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  if (!isRealDate(year, month, day)) return "";
  return `${pad2(day)}-${pad2(month)}-${year}`;
}

/**
 * Teks tampil (DD-MM-YYYY, DDMMYYYY, DD/MM/YYYY, atau paste ISO
 * YYYY-MM-DD) -> ISO `YYYY-MM-DD`. Null bila tidak valid.
 */
export function displayDateToIso(display: string | null | undefined): string | null {
  if (!display) return null;
  const text = display.trim();
  if (text === "") return null;

  const isoPaste = /^(\d{4})-(\d{1,2})-(\d{1,2})$/.exec(text);
  if (isoPaste) {
    const year = Number(isoPaste[1]);
    const month = Number(isoPaste[2]);
    const day = Number(isoPaste[3]);
    return isRealDate(year, month, day)
      ? `${year}-${pad2(month)}-${pad2(day)}`
      : null;
  }

  const displayParts = /^(\d{1,2})-(\d{1,2})-(\d{4})$/.exec(text);
  if (displayParts) {
    const day = Number(displayParts[1]);
    const month = Number(displayParts[2]);
    const year = Number(displayParts[3]);
    return isRealDate(year, month, day)
      ? `${year}-${pad2(month)}-${pad2(day)}`
      : null;
  }

  const digits = text.replace(/\D/g, "");
  if (digits.length !== 8) return null;
  const day = Number(digits.slice(0, 2));
  const month = Number(digits.slice(2, 4));
  const year = Number(digits.slice(4, 8));
  return isRealDate(year, month, day) ? `${year}-${pad2(month)}-${pad2(day)}` : null;
}

/**
 * Tanggal hari ini menurut kalender WIB (`Asia/Jakarta`) dalam bentuk
 * ISO `YYYY-MM-DD`. Dipakai untuk batas 7 hari terakhir kasir.
 */
export function todayWibIso(now: Date = new Date()): string {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: "Asia/Jakarta",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(now);
  const get = (type: Intl.DateTimeFormatPartTypes): string =>
    parts.find((part) => part.type === type)?.value ?? "";
  return `${get("year")}-${get("month")}-${get("day")}`;
}

/** Geser tanggal ISO `YYYY-MM-DD` sebanyak `days` hari kalender. */
export function shiftIsoDate(iso: string, days: number): string {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(iso);
  if (!match) return iso;
  const date = new Date(
    Date.UTC(Number(match[1]), Number(match[2]) - 1, Number(match[3]) + days),
  );
  return `${date.getUTCFullYear()}-${pad2(date.getUTCMonth() + 1)}-${pad2(
    date.getUTCDate(),
  )}`;
}

/**
 * Mask ketikan/paste menjadi bentuk tampil DD-MM-YYYY secara bertahap.
 * Menghapus huruf, memotong maksimal 8 digit (10 karakter tampil),
 * dan menormalkan paste ISO/slash ke urutan DD-MM-YYYY.
 */
export function maskDateInput(raw: string): string {
  const text = raw.trim();

  const isoPaste = /^(\d{4})-(\d{1,2})-(\d{1,2})$/.exec(text);
  if (isoPaste) {
    return `${pad2(Number(isoPaste[3]))}-${pad2(Number(isoPaste[2]))}-${isoPaste[1]}`;
  }

  const digits = text.replace(/\D/g, "").slice(0, 8);
  if (digits.length <= 2) return digits;
  if (digits.length <= 4) return `${digits.slice(0, 2)}-${digits.slice(2)}`;
  return `${digits.slice(0, 2)}-${digits.slice(2, 4)}-${digits.slice(4)}`;
}
