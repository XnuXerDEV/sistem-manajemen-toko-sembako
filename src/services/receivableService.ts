import { supabase } from "../lib/supabase";
import {
  asRecord,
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
 * Layanan piutang pelanggan (Tahap 7d): ringkasan, detail pelanggan, dan
 * pencatatan pembayaran. Nominal BIGINT dinormalkan menjadi string bilangan
 * bulat. Pembayaran tunai oleh KASIR wajib persetujuan RECEIVABLE_PAYMENT
 * dan sesi kas terbuka; OWNER/ADMIN mengirim approval null.
 */
export class ReceivableServiceError extends Error {
  readonly code?: string;
  readonly details?: Record<string, unknown>;

  constructor(
    message: string,
    code?: string,
    details?: Record<string, unknown>,
  ) {
    super(message);
    this.name = "ReceivableServiceError";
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
    throw new ReceivableServiceError(parsed.message, parsed.code, parsed.details);
  }
  return parsed.data;
}

export interface ReceivableSummaryItem {
  customerId: string;
  customerName: string;
  customerPhone: string | null;
  outstanding: string;
  openReceivableCount: number;
  oldestOpenDate: string | null;
}

export interface ReceivableSummaryPage {
  items: ReceivableSummaryItem[];
  total: number;
  totalOutstanding: string;
  totalOpenReceivableCount: number;
  limit: number;
  offset: number;
}

export async function receivableSummaryList(input?: {
  search?: string | null;
  onlyOutstanding?: boolean;
  limit?: number;
  offset?: number;
}): Promise<ReceivableSummaryPage> {
  const limit = input?.limit ?? 20;
  const offset = input?.offset ?? 0;
  const { data, error } = await supabase.rpc("receivable_summary_list", {
    p_search: input?.search ?? null,
    p_only_outstanding: input?.onlyOutstanding ?? true,
    p_limit: limit,
    p_offset: offset,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat daftar piutang."),
    "daftar piutang",
  );
  const totals = asRecord(record.totals, "total piutang");
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "piutang pelanggan");
      return {
        customerId: reqString(item, "customer_id"),
        customerName: reqString(item, "customer_name"),
        customerPhone: optString(item, "customer_phone"),
        outstanding: reqMoney(item, "outstanding"),
        openReceivableCount: reqCount(item, "open_receivable_count"),
        oldestOpenDate: optString(item, "oldest_open_date"),
      };
    }),
    total: reqCount(record, "total"),
    totalOutstanding: reqMoney(totals, "total_outstanding"),
    totalOpenReceivableCount: reqCount(totals, "open_receivable_count"),
    limit: reqCount(record, "limit"),
    offset: reqCount(record, "offset"),
  };
}

export interface ReceivableItem {
  receivableId: string;
  saleId: string;
  saleNumber: string;
  soldAt: string;
  createdAt: string;
  originalAmount: string;
  paidTotal: string;
  remaining: string;
  status: "OPEN" | "PAID" | string;
}

export interface ReceivablePaymentHistoryItem {
  paymentId: string;
  paymentGroupId: string;
  paymentNumber: string;
  receivableId: string;
  saleNumber: string;
  amount: string;
  method: string;
  paidAt: string;
  note: string | null;
  receivedByName: string;
}

export interface ReceivableCustomerDetail {
  customerId: string;
  customerName: string;
  customerPhone: string | null;
  customerCategory: string | null;
  customerIsActive: boolean;
  outstanding: string;
  openReceivableCount: number;
  receivables: ReceivableItem[];
  payments: ReceivablePaymentHistoryItem[];
}

export async function receivableCustomerGet(
  customerId: string,
): Promise<ReceivableCustomerDetail> {
  const { data, error } = await supabase.rpc("receivable_customer_get", {
    p_customer_id: customerId,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat detail piutang pelanggan."),
    "detail piutang pelanggan",
  );
  return {
    customerId: reqString(record, "customer_id"),
    customerName: reqString(record, "customer_name"),
    customerPhone: optString(record, "customer_phone"),
    customerCategory: optString(record, "customer_category"),
    customerIsActive: reqBoolean(record, "customer_is_active"),
    outstanding: reqMoney(record, "outstanding"),
    openReceivableCount: reqCount(record, "open_receivable_count"),
    receivables: reqArray(record, "receivables").map((value) => {
      const item = asRecord(value, "piutang");
      return {
        receivableId: reqString(item, "receivable_id"),
        saleId: reqString(item, "sale_id"),
        saleNumber: reqString(item, "sale_number"),
        soldAt: reqString(item, "sold_at"),
        createdAt: reqString(item, "created_at"),
        originalAmount: reqMoney(item, "original_amount"),
        paidTotal: reqMoney(item, "paid_total"),
        remaining: reqMoney(item, "remaining"),
        status: reqString(item, "status"),
      };
    }),
    payments: reqArray(record, "payments").map((value) => {
      const item = asRecord(value, "riwayat pembayaran piutang");
      return {
        paymentId: reqString(item, "payment_id"),
        paymentGroupId: reqString(item, "payment_group_id"),
        paymentNumber: reqString(item, "payment_number"),
        receivableId: reqString(item, "receivable_id"),
        saleNumber: reqString(item, "sale_number"),
        amount: reqMoney(item, "amount"),
        method: reqString(item, "method"),
        paidAt: reqString(item, "paid_at"),
        note: optString(item, "note"),
        receivedByName: reqString(item, "received_by_name"),
      };
    }),
  };
}

export interface ReceivableAllocation {
  paymentId: string;
  receivableId: string;
  saleId: string;
  amount: string;
  paidTotal: string;
  remaining: string;
  status: string;
}

export interface ReceivablePaymentResult {
  paymentGroupId: string;
  paymentNumber: string;
  customerId: string;
  amount: string;
  method: string;
  paidAt: string;
  note: string | null;
  allocations: ReceivableAllocation[];
  receivableCount: number;
  totalOutstandingBefore: string;
  remainingTotalAfter: string;
  idempotencyKey: string;
}

export async function receivablePaymentRecord(input: {
  customerId: string;
  amount: string | number;
  method: "CASH" | "TRANSFER";
  approvalId: string | null;
  note: string | null;
  idempotencyKey: string;
  cashierSession?: {
    cashierSessionId: string | null;
    epoch: number | string | null;
  } | null;
}): Promise<ReceivablePaymentResult> {
  const { data, error } = await supabase.rpc("receivable_payment_record", {
    p_customer_id: input.customerId,
    p_amount: String(input.amount),
    p_method: input.method,
    p_approval_id: input.approvalId,
    p_note: input.note,
    p_idempotency_key: input.idempotencyKey,
    p_cashier_session_id: input.cashierSession?.cashierSessionId ?? null,
    p_epoch:
      input.cashierSession?.epoch == null
        ? null
        : String(input.cashierSession.epoch),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal menyimpan pembayaran piutang."),
    "pembayaran piutang",
  );
  return {
    paymentGroupId: reqString(record, "payment_group_id"),
    paymentNumber: reqString(record, "payment_number"),
    customerId: reqString(record, "customer_id"),
    amount: reqMoney(record, "amount"),
    method: reqString(record, "method"),
    paidAt: reqString(record, "paid_at"),
    note: optString(record, "note"),
    allocations: reqArray(record, "allocations").map((value) => {
      const item = asRecord(value, "alokasi pembayaran");
      return {
        paymentId: reqString(item, "payment_id"),
        receivableId: reqString(item, "receivable_id"),
        saleId: reqString(item, "sale_id"),
        amount: reqMoney(item, "amount"),
        paidTotal: reqMoney(item, "paid_total"),
        remaining: reqMoney(item, "remaining"),
        status: reqString(item, "status"),
      };
    }),
    receivableCount: reqCount(record, "receivable_count"),
    totalOutstandingBefore: reqMoney(record, "total_outstanding_before"),
    remainingTotalAfter: reqMoney(record, "remaining_total_after"),
    idempotencyKey: reqString(record, "idempotency_key"),
  };
}
