import { supabase } from "../lib/supabase";
import {
  asRecord,
  isRecord,
  optString,
  parseRpcResponse,
  RpcFormatError,
  reqArray,
  reqBoolean,
  reqCount,
  reqMoney,
  reqString,
  type ParsedRpc,
} from "./rpcService";

/**
 * Layanan baca buku besar (Tahap 9a-2). Nama RPC, parameter, dan kunci hasil
 * mengikuti migration `20261230100000_ledger_foundation.sql`.
 *
 * Kontrak server–klien:
 * - `account_list`, `journal_list`, `journal_get`, `account_ledger`,
 *   `trial_balance` semuanya STABLE read-only; OWNER/ADMIN boleh, kasir
 *   ditolak server dengan `AUTH2` ("Hanya OWNER atau ADMIN yang boleh
 *   membaca data keuangan ini.").
 * - `{ok:false}` dilempar sebagai `LedgerServiceError` kind `business`
 *   dengan pesan `KODE: pesan server` apa adanya. Galat jaringan, PostgREST,
 *   dan format respons dibedakan lewat `kind`.
 * - Nominal BIGINT Rupiah dinormalkan ke string bilangan bulat kanonik.
 *   `memo` opsional (hilang atau `null` diterima), `posted_by` dan relasi
 *   pembalik/pembalikan bisa `null`.
 * - Parameter opsional `null` hanya dikirim di level atas argumen RPC;
 *   tidak ada objek berisi `null` bersarang.
 * - `accountLedger` selalu mengirim `p_from` dan `p_to` (wajib).
 */
export type LedgerErrorKind = "business" | "network" | "parse" | "server";

export class LedgerServiceError extends Error {
  readonly code?: string;
  readonly details?: Record<string, unknown>;
  readonly kind: LedgerErrorKind;

  constructor(
    message: string,
    code?: string,
    details?: Record<string, unknown>,
    kind: LedgerErrorKind = "business",
  ) {
    super(message);
    this.name = "LedgerServiceError";
    this.code = code;
    this.details = details;
    this.kind = kind;
  }
}

const CODE_MESSAGES: Record<string, string> = {
  AUTH1: "Membutuhkan pengguna terautentikasi.",
  AUTH2: "Hanya OWNER atau ADMIN yang boleh membaca data keuangan ini.",
  MD02: "Data yang dikirim belum lengkap atau tidak valid.",
  MD03: "Data tidak ditemukan.",
};

/**
 * Format galat bisnis `{ok:false}`: selalu `KODE: pesan server` apa adanya.
 * Pesan cadangan hanya dipakai bila server mengirim pesan kosong.
 */
export function describeLedgerError(
  code: string | undefined,
  rawMessage: string,
): string | null {
  const message = rawMessage.trim();
  if (!code) return message || null;
  const body = message || CODE_MESSAGES[code] || "";
  return body ? `${code}: ${body}` : code;
}

async function callRpc<T>(
  rpcName: string,
  args: Record<string, unknown>,
  fallback: string,
): Promise<T> {
  let data: unknown;
  let error: { code?: string; message?: string } | null;
  try {
    const response = (await supabase.rpc(rpcName, args)) as {
      data: unknown;
      error: { code?: string; message?: string } | null;
    };
    data = response.data;
    error = response.error;
  } catch (cause: unknown) {
    const detail = cause instanceof Error ? cause.message : String(cause);
    throw new LedgerServiceError(
      `Tidak dapat terhubung ke server (${rpcName}): ${detail}. Periksa koneksi lalu coba lagi.`,
      undefined,
      undefined,
      "network",
    );
  }

  if (error) {
    const code = error.code ?? undefined;
    const detail = error.message || "tanpa pesan";
    throw new LedgerServiceError(
      `Galat server (${rpcName}): ${code ? `${code}: ` : ""}${detail}`,
      code,
      undefined,
      "server",
    );
  }

  if (!isRecord(data) || typeof data.ok !== "boolean") {
    throw new LedgerServiceError(
      `Respons server tidak valid (${rpcName}): Format respons RPC tidak valid.`,
      undefined,
      undefined,
      "parse",
    );
  }

  const parsed: ParsedRpc<T> = parseRpcResponse<T>(data, null, fallback);
  if (!parsed.ok) {
    throw new LedgerServiceError(
      describeLedgerError(parsed.code, parsed.message) ??
        parsed.message ??
        fallback,
      parsed.code,
      parsed.details,
      "business",
    );
  }
  return parsed.data;
}

function parseOrThrow<T>(rpcName: string, parse: () => T): T {
  try {
    return parse();
  } catch (cause: unknown) {
    if (cause instanceof LedgerServiceError) throw cause;
    if (cause instanceof RpcFormatError) {
      throw new LedgerServiceError(
        `Respons server tidak valid (${rpcName}): ${cause.message}`,
        undefined,
        undefined,
        "parse",
      );
    }
    throw cause;
  }
}

// ---------------------------------------------------------------------------
// Akun
// ---------------------------------------------------------------------------

export interface LedgerAccount {
  accountId: string;
  code: string;
  name: string;
  accountType: string;
  normalBalance: string;
  isSystem: boolean;
  isActive: boolean;
  createdAt: string;
}

export interface AccountListResult {
  items: LedgerAccount[];
  total: number;
  includeInactive: boolean;
}

export async function accountList(input?: {
  includeInactive?: boolean;
}): Promise<AccountListResult> {
  const data = await callRpc<unknown>(
    "account_list",
    { p_include_inactive: input?.includeInactive ?? false },
    "Gagal memuat daftar akun.",
  );
  return parseOrThrow("account_list", () => {
    const record = asRecord(data, "daftar akun");
    return {
      items: reqArray(record, "items").map((value) => {
        const item = asRecord(value, "item daftar akun");
        return {
          accountId: reqString(item, "account_id"),
          code: reqString(item, "code"),
          name: reqString(item, "name"),
          accountType: reqString(item, "account_type"),
          normalBalance: reqString(item, "normal_balance"),
          isSystem: reqBoolean(item, "is_system"),
          isActive: reqBoolean(item, "is_active"),
          createdAt: reqString(item, "created_at"),
        };
      }),
      total: reqCount(record, "total"),
      includeInactive: reqBoolean(record, "include_inactive"),
    };
  });
}

// ---------------------------------------------------------------------------
// Ringkasan jurnal bersama (journal_list & journal_get)
// ---------------------------------------------------------------------------

export interface JournalEntrySummary {
  entryId: string;
  journalNumber: string;
  entryDate: string;
  postedAt: string;
  postedBy: string | null;
  description: string;
  sourceType: string;
  sourceId: string | null;
  sourceEvent: string;
  contentHash: string;
  lineCount: number;
  total: string;
  totalDebit: string;
  totalCredit: string;
  isReversal: boolean;
  isReversed: boolean;
  reversesEntryId: string | null;
  reversesJournalNumber: string | null;
  reversedEntryId: string | null;
  reversalEntryId: string | null;
  reversalJournalNumber: string | null;
}

function parseJournalSummary(
  record: Record<string, unknown>,
): JournalEntrySummary {
  return {
    entryId: reqString(record, "entry_id"),
    journalNumber: reqString(record, "journal_number"),
    entryDate: reqString(record, "entry_date"),
    postedAt: reqString(record, "posted_at"),
    postedBy: optString(record, "posted_by"),
    description: reqString(record, "description"),
    sourceType: reqString(record, "source_type"),
    sourceId: optString(record, "source_id"),
    sourceEvent: reqString(record, "source_event"),
    contentHash: reqString(record, "content_hash"),
    lineCount: reqCount(record, "line_count"),
    total: reqMoney(record, "total"),
    totalDebit: reqMoney(record, "total_debit"),
    totalCredit: reqMoney(record, "total_credit"),
    isReversal: reqBoolean(record, "is_reversal"),
    isReversed: reqBoolean(record, "is_reversed"),
    reversesEntryId: optString(record, "reverses_entry_id"),
    reversesJournalNumber: optString(record, "reverses_journal_number"),
    reversedEntryId: optString(record, "reversed_entry_id"),
    reversalEntryId: optString(record, "reversal_entry_id"),
    reversalJournalNumber: optString(record, "reversal_journal_number"),
  };
}

// ---------------------------------------------------------------------------
// Daftar jurnal
// ---------------------------------------------------------------------------

export interface JournalListPage {
  items: JournalEntrySummary[];
  total: number;
  limit: number;
  offset: number;
}

export async function journalList(input?: {
  dateFrom?: string | null;
  dateTo?: string | null;
  sourceType?: string | null;
  accountCode?: string | null;
  limit?: number;
  offset?: number;
}): Promise<JournalListPage> {
  const data = await callRpc<unknown>(
    "journal_list",
    {
      p_from: input?.dateFrom || null,
      p_to: input?.dateTo || null,
      p_source_type: input?.sourceType || null,
      p_account_code: input?.accountCode || null,
      p_limit: input?.limit ?? 50,
      p_offset: input?.offset ?? 0,
    },
    "Gagal memuat daftar jurnal.",
  );
  return parseOrThrow("journal_list", () => {
    const record = asRecord(data, "daftar jurnal");
    return {
      items: reqArray(record, "items").map((value) =>
        parseJournalSummary(asRecord(value, "item daftar jurnal")),
      ),
      total: reqCount(record, "total"),
      limit: reqCount(record, "limit"),
      offset: reqCount(record, "offset"),
    };
  });
}

// ---------------------------------------------------------------------------
// Detail jurnal
// ---------------------------------------------------------------------------

export interface JournalLine {
  lineId: string;
  lineNo: number;
  accountId: string;
  accountCode: string;
  accountName: string;
  debit: string;
  credit: string;
  /** `null` bila server tidak mengirim `memo` atau mengirim `null`. */
  memo: string | null;
}

export interface JournalDetail extends JournalEntrySummary {
  lines: JournalLine[];
}

export async function journalGet(entryId: string): Promise<JournalDetail> {
  const data = await callRpc<unknown>(
    "journal_get",
    { p_entry_id: entryId },
    "Gagal memuat detail jurnal.",
  );
  return parseOrThrow("journal_get", () => {
    const record = asRecord(data, "detail jurnal");
    return {
      ...parseJournalSummary(record),
      lines: reqArray(record, "lines").map((value) => {
        const line = asRecord(value, "baris jurnal");
        return {
          lineId: reqString(line, "line_id"),
          lineNo: reqCount(line, "line_no"),
          accountId: reqString(line, "account_id"),
          accountCode: reqString(line, "account_code"),
          accountName: reqString(line, "account_name"),
          debit: reqMoney(line, "debit"),
          credit: reqMoney(line, "credit"),
          memo: optString(line, "memo"),
        };
      }),
    };
  });
}

// ---------------------------------------------------------------------------
// Buku besar per akun
// ---------------------------------------------------------------------------

export interface AccountLedgerItem {
  entryId: string;
  entryDate: string;
  journalNumber: string;
  description: string;
  lineNo: number;
  debit: string;
  credit: string;
  runningBalance: string;
  memo: string | null;
}

export interface AccountLedgerResult {
  accountId: string;
  accountCode: string;
  accountName: string;
  accountType: string;
  normalBalance: string;
  from: string;
  to: string;
  openingBalance: string;
  periodDebit: string;
  periodCredit: string;
  closingBalance: string;
  items: AccountLedgerItem[];
  total: number;
  limit: number;
  offset: number;
}

/** `dateFrom` dan `dateTo` wajib; keduanya selalu dikirim sebagai p_from/p_to. */
export async function accountLedger(input: {
  accountCode: string;
  dateFrom: string;
  dateTo: string;
  limit?: number;
  offset?: number;
}): Promise<AccountLedgerResult> {
  const data = await callRpc<unknown>(
    "account_ledger",
    {
      p_account_code: input.accountCode,
      p_from: input.dateFrom,
      p_to: input.dateTo,
      p_limit: input.limit ?? 50,
      p_offset: input.offset ?? 0,
    },
    "Gagal memuat buku besar akun.",
  );
  return parseOrThrow("account_ledger", () => {
    const record = asRecord(data, "buku besar akun");
    return {
      accountId: reqString(record, "account_id"),
      accountCode: reqString(record, "account_code"),
      accountName: reqString(record, "account_name"),
      accountType: reqString(record, "account_type"),
      normalBalance: reqString(record, "normal_balance"),
      from: reqString(record, "from"),
      to: reqString(record, "to"),
      openingBalance: reqMoney(record, "opening_balance"),
      periodDebit: reqMoney(record, "period_debit"),
      periodCredit: reqMoney(record, "period_credit"),
      closingBalance: reqMoney(record, "closing_balance"),
      items: reqArray(record, "items").map((value) => {
        const item = asRecord(value, "mutasi buku besar");
        return {
          entryId: reqString(item, "entry_id"),
          entryDate: reqString(item, "entry_date"),
          journalNumber: reqString(item, "journal_number"),
          description: reqString(item, "description"),
          lineNo: reqCount(item, "line_no"),
          debit: reqMoney(item, "debit"),
          credit: reqMoney(item, "credit"),
          runningBalance: reqMoney(item, "running_balance"),
          memo: optString(item, "memo"),
        };
      }),
      total: reqCount(record, "total"),
      limit: reqCount(record, "limit"),
      offset: reqCount(record, "offset"),
    };
  });
}

// ---------------------------------------------------------------------------
// Neraca saldo
// ---------------------------------------------------------------------------

export interface TrialBalanceItem {
  accountId: string;
  accountCode: string;
  accountName: string;
  accountType: string;
  normalBalance: string;
  totalDebit: string;
  totalCredit: string;
  balance: string;
}

export interface TrialBalanceResult {
  asOf: string;
  items: TrialBalanceItem[];
  totalDebit: string;
  totalCredit: string;
  balanced: boolean;
}

export async function trialBalance(input?: {
  asOf?: string | null;
}): Promise<TrialBalanceResult> {
  const data = await callRpc<unknown>(
    "trial_balance",
    { p_as_of: input?.asOf || null },
    "Gagal memuat neraca saldo.",
  );
  return parseOrThrow("trial_balance", () => {
    const record = asRecord(data, "neraca saldo");
    return {
      asOf: reqString(record, "as_of"),
      items: reqArray(record, "items").map((value) => {
        const item = asRecord(value, "baris neraca saldo");
        return {
          accountId: reqString(item, "account_id"),
          accountCode: reqString(item, "account_code"),
          accountName: reqString(item, "account_name"),
          accountType: reqString(item, "account_type"),
          normalBalance: reqString(item, "normal_balance"),
          totalDebit: reqMoney(item, "total_debit"),
          totalCredit: reqMoney(item, "total_credit"),
          balance: reqMoney(item, "balance"),
        };
      }),
      totalDebit: reqMoney(record, "total_debit"),
      totalCredit: reqMoney(record, "total_credit"),
      balanced: reqBoolean(record, "balanced"),
    };
  });
}
