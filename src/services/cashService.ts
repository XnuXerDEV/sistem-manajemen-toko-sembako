import { supabase } from "../lib/supabase";
import {
  asRecord,
  moneyText,
  optMoney,
  optString,
  parseRpcResponse,
  reqArray,
  reqBoolean,
  reqCount,
  reqMoney,
  reqString,
  type ParsedRpc,
} from "./rpcService";

/**
 * Layanan sesi kas (Tahap 7b): buka, ringkasan, pengeluaran, tambah modal,
 * blind count, tutup, dan riwayat. Nominal BIGINT dinormalkan ke string
 * bilangan bulat. Sesi kasir perangkat dikirim pemanggil (KASIR) atau null
 * (OWNER/ADMIN).
 */
export class CashServiceError extends Error {
  readonly code?: string;
  readonly details?: Record<string, unknown>;

  constructor(
    message: string,
    code?: string,
    details?: Record<string, unknown>,
  ) {
    super(message);
    this.name = "CashServiceError";
    this.code = code;
    this.details = details;
  }
}

function unwrap<T>(
  data: unknown,
  error: { code?: string; message?: string } | null,
  fallback: string,
): T {
  const parsed: ParsedRpc<T> = parseRpcResponse<T>(data, error, fallback);
  if (!parsed.ok) {
    throw new CashServiceError(parsed.message, parsed.code, parsed.details);
  }
  return parsed.data;
}

export interface CashierSessionParams {
  cashierSessionId: string | null;
  epoch: number | string | null;
}

function cashierArgs(params?: CashierSessionParams | null) {
  return {
    p_cashier_session_id: params?.cashierSessionId ?? null,
    p_epoch: params?.epoch == null ? null : String(params.epoch),
  };
}

function reqMoneyOrNull(record: Record<string, unknown>, key: string): string | null {
  return reqMoney(record, key);
}

export interface CashSessionOpenResult {
  cashSessionId: string;
  status: string;
  openedAt: string;
  openingFloat: string;
  idempotencyKey: string;
}

export async function cashSessionOpen(input: {
  pin: string;
  openingFloat: string | number;
  idempotencyKey: string;
  cashierSession?: CashierSessionParams | null;
}): Promise<CashSessionOpenResult> {
  const { data, error } = await supabase.rpc("cash_session_open", {
    p_pin: input.pin,
    p_opening_float: String(input.openingFloat),
    p_idempotency_key: input.idempotencyKey,
    ...cashierArgs(input.cashierSession),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal membuka sesi kas."),
    "sesi kas",
  );
  return {
    cashSessionId: reqString(record, "cash_session_id"),
    status: reqString(record, "status"),
    openedAt: reqString(record, "opened_at"),
    openingFloat: reqMoney(record, "opening_float"),
    idempotencyKey: reqString(record, "idempotency_key"),
  };
}

export interface CashSessionCurrent {
  cashSessionId: string;
  status: "OPEN" | "COUNTED" | string;
  openedAt: string;
  openedByName: string;
  movementCount: number;
}

export async function cashSessionCurrent(): Promise<CashSessionCurrent | null> {
  const { data, error } = await supabase.rpc("cash_session_current", {});
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat sesi kas aktif."),
    "sesi kas aktif",
  );
  if (record.session === null || record.session === undefined) return null;
  const session = asRecord(record.session, "sesi kas aktif");
  return {
    cashSessionId: reqString(session, "cash_session_id"),
    status: reqString(session, "status"),
    openedAt: reqString(session, "opened_at"),
    openedByName: reqString(session, "opened_by_name"),
    movementCount: reqCount(session, "movement_count"),
  };
}

export type CashMovementKind =
  | "OPENING_FLOAT"
  | "SALE_CASH"
  | "RECEIVABLE_CASH"
  | "EXPENSE"
  | "FLOAT_ADDITION"
  | string;

export interface CashMovement {
  movementId: string;
  kind: CashMovementKind;
  direction: "IN" | "OUT" | string;
  amount: string;
  category: string | null;
  note: string | null;
  refType: string | null;
  refId: string | null;
  createdByName: string;
  createdAt: string;
}

export interface CashSessionDetail {
  cashSessionId: string;
  status: "OPEN" | "COUNTED" | "CLOSED" | string;
  openedAt: string;
  openedBy: string;
  openedByName: string;
  closedAt: string | null;
  closedBy: string | null;
  closedByName: string | null;
  movements: CashMovement[];
  expectedAmount: string | null;
  countedAmount: string | null;
  difference: string | null;
  differenceReason: string | null;
}

function parseMovement(value: unknown): CashMovement {
  const record = asRecord(value, "pergerakan kas");
  return {
    movementId: reqString(record, "movement_id"),
    kind: reqString(record, "kind"),
    direction: reqString(record, "direction"),
    amount: reqMoney(record, "amount"),
    category: optString(record, "category"),
    note: optString(record, "note"),
    refType: optString(record, "ref_type"),
    refId: optString(record, "ref_id"),
    createdByName: reqString(record, "created_by_name"),
    createdAt: reqString(record, "created_at"),
  };
}

export async function cashSessionGet(sessionId: string): Promise<CashSessionDetail> {
  const { data, error } = await supabase.rpc("cash_session_get", {
    p_session_id: sessionId,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat rincian sesi kas."),
    "rincian sesi kas",
  );
  return {
    cashSessionId: reqString(record, "cash_session_id"),
    status: reqString(record, "status"),
    openedAt: reqString(record, "opened_at"),
    openedBy: reqString(record, "opened_by"),
    openedByName: reqString(record, "opened_by_name"),
    closedAt: optString(record, "closed_at"),
    closedBy: optString(record, "closed_by"),
    closedByName: optString(record, "closed_by_name"),
    movements: reqArray(record, "movements").map(parseMovement),
    expectedAmount: optMoney(record, "expected_amount"),
    countedAmount: optMoney(record, "counted_amount"),
    difference: optMoney(record, "difference"),
    differenceReason: optString(record, "difference_reason"),
  };
}

export interface CashSessionListItem {
  cashSessionId: string;
  status: string;
  openedAt: string;
  openedByName: string;
  closedAt: string | null;
  closedByName: string | null;
  expectedAmount: string | null;
  countedAmount: string | null;
  difference: string | null;
  differenceReason: string | null;
}

export interface CashSessionListPage {
  items: CashSessionListItem[];
  total: number;
  limit: number;
  offset: number;
}

export async function cashSessionList(input?: {
  limit?: number;
  offset?: number;
  status?: "OPEN" | "COUNTED" | "CLOSED" | null;
}): Promise<CashSessionListPage> {
  const limit = input?.limit ?? 20;
  const offset = input?.offset ?? 0;
  const { data, error } = await supabase.rpc("cash_session_list", {
    p_limit: limit,
    p_offset: offset,
    p_status: input?.status ?? null,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat riwayat sesi kas."),
    "riwayat sesi kas",
  );
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "sesi kas");
      const closed = item.status === "CLOSED";
      return {
        cashSessionId: reqString(item, "cash_session_id"),
        status: reqString(item, "status"),
        openedAt: reqString(item, "opened_at"),
        openedByName: reqString(item, "opened_by_name"),
        closedAt: optString(item, "closed_at"),
        closedByName: optString(item, "closed_by_name"),
        expectedAmount: closed ? reqMoneyOrNull(item, "expected_amount") : null,
        countedAmount: closed ? reqMoneyOrNull(item, "counted_amount") : null,
        difference: closed ? reqMoneyOrNull(item, "difference") : null,
        differenceReason: closed ? optString(item, "difference_reason") : null,
      };
    }),
    total: reqCount(record, "total"),
    limit: reqCount(record, "limit"),
    offset: reqCount(record, "offset"),
  };
}

export interface CashExpenseResult {
  movementId: string;
  cashSessionId: string;
  kind: string;
  amount: string;
  category: string;
  note: string | null;
  idempotencyKey: string;
}

export async function cashExpenseRecord(input: {
  cashSessionId: string;
  amount: string | number;
  category: "OPERASIONAL" | "BELANJA_KECIL" | "LAINNYA";
  note: string;
  approvalId: string | null;
  idempotencyKey: string;
  cashierSession?: CashierSessionParams | null;
}): Promise<CashExpenseResult> {
  const { data, error } = await supabase.rpc("cash_expense_record", {
    p_cash_session_id: input.cashSessionId,
    p_amount: String(input.amount),
    p_category: input.category,
    p_note: input.note,
    p_approval_id: input.approvalId,
    p_idempotency_key: input.idempotencyKey,
    ...cashierArgs(input.cashierSession),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal mencatat pengeluaran kas."),
    "pengeluaran kas",
  );
  return {
    movementId: reqString(record, "movement_id"),
    cashSessionId: reqString(record, "cash_session_id"),
    kind: reqString(record, "kind"),
    amount: reqMoney(record, "amount"),
    category: reqString(record, "category"),
    note: optString(record, "note"),
    idempotencyKey: reqString(record, "idempotency_key"),
  };
}

export interface CashFloatAddResult {
  movementId: string;
  cashSessionId: string;
  kind: string;
  amount: string;
  idempotencyKey: string;
}

export async function cashFloatAdd(input: {
  cashSessionId: string;
  amount: string | number;
  approvalId: string;
  idempotencyKey: string;
  cashierSession?: CashierSessionParams | null;
}): Promise<CashFloatAddResult> {
  const { data, error } = await supabase.rpc("cash_float_add", {
    p_cash_session_id: input.cashSessionId,
    p_amount: String(input.amount),
    p_approval_id: input.approvalId,
    p_idempotency_key: input.idempotencyKey,
    ...cashierArgs(input.cashierSession),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal menambah modal kas."),
    "tambah modal kas",
  );
  return {
    movementId: reqString(record, "movement_id"),
    cashSessionId: reqString(record, "cash_session_id"),
    kind: reqString(record, "kind"),
    amount: reqMoney(record, "amount"),
    idempotencyKey: reqString(record, "idempotency_key"),
  };
}

export interface CashCountSubmitResult {
  cashSessionId: string;
  status: string;
  countedAmount: string;
  expectedAmount: string;
  difference: string;
  needsReason: boolean;
  countedBy: string;
  countedAt: string;
  idempotencyKey: string;
}

export async function cashCountSubmit(input: {
  cashSessionId: string;
  countedAmount: string | number;
  denominations: Record<string, string> | null;
  idempotencyKey: string;
  cashierSession?: CashierSessionParams | null;
}): Promise<CashCountSubmitResult> {
  const { data, error } = await supabase.rpc("cash_count_submit", {
    p_cash_session_id: input.cashSessionId,
    p_counted_amount: String(input.countedAmount),
    p_denominations: input.denominations,
    p_idempotency_key: input.idempotencyKey,
    ...cashierArgs(input.cashierSession),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal mengirim hitungan fisik."),
    "hitungan fisik",
  );
  return {
    cashSessionId: reqString(record, "cash_session_id"),
    status: reqString(record, "status"),
    countedAmount: reqMoney(record, "counted_amount"),
    expectedAmount: reqMoney(record, "expected_amount"),
    difference: reqMoney(record, "difference"),
    needsReason: reqBoolean(record, "needs_reason"),
    countedBy: reqString(record, "counted_by"),
    countedAt: reqString(record, "counted_at"),
    idempotencyKey: reqString(record, "idempotency_key"),
  };
}

export interface CashSessionCloseResult {
  cashSessionId: string;
  status: string;
  expectedAmount: string;
  countedAmount: string;
  difference: string;
  differenceReason: string | null;
  closedBy: string;
  closedAt: string;
  idempotencyKey: string;
}

export async function cashSessionClose(input: {
  cashSessionId: string;
  pin: string;
  reason: string | null;
  idempotencyKey: string;
  cashierSession?: CashierSessionParams | null;
}): Promise<CashSessionCloseResult> {
  const { data, error } = await supabase.rpc("cash_session_close", {
    p_cash_session_id: input.cashSessionId,
    p_pin: input.pin,
    p_reason: input.reason,
    p_idempotency_key: input.idempotencyKey,
    ...cashierArgs(input.cashierSession),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal menutup sesi kas."),
    "tutup sesi kas",
  );
  return {
    cashSessionId: reqString(record, "cash_session_id"),
    status: reqString(record, "status"),
    expectedAmount: reqMoney(record, "expected_amount"),
    countedAmount: reqMoney(record, "counted_amount"),
    difference: reqMoney(record, "difference"),
    differenceReason: optString(record, "difference_reason"),
    closedBy: reqString(record, "closed_by"),
    closedAt: reqString(record, "closed_at"),
    idempotencyKey: reqString(record, "idempotency_key"),
  };
}

export function cashAmountText(value: string | null | undefined): string {
  return moneyText(value, "amount") ?? "0";
}
