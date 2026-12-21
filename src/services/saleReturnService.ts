import { supabase } from "../lib/supabase";
import {
  asRecord,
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
 * Layanan retur penjualan & pembatalan (Tahap 8c-1): data yang dapat diretur,
 * pratinjau, simpan retur, daftar/detail retur, pratinjau void, void, serta
 * daftar/detail void. Nama RPC, parameter, dan kunci hasil mengikuti migration
 * `20261224100000_sale_returns.sql` dan `20261225100000_sale_voids.sql`.
 *
 * Nominal BIGINT dinormalkan ke string bilangan bulat; kuantitas ke string
 * desimal kanonik. Sesi kasir perangkat dikirim KASIR lewat parameter
 * `cashierSession` (OWNER/ADMIN mengirim null).
 */
export class SaleReturnServiceError extends Error {
  readonly code?: string;
  readonly details?: Record<string, unknown>;

  constructor(
    message: string,
    code?: string,
    details?: Record<string, unknown>,
  ) {
    super(message);
    this.name = "SaleReturnServiceError";
    this.code = code;
    this.details = details;
  }
}

export interface CashierSessionParams {
  cashierSessionId: string | null;
  epoch: number | string | null;
}

const SAL02_REASON_MESSAGES: Record<string, string> = {
  ALREADY_VOIDED: "Transaksi sudah dibatalkan.",
  HAS_RETURNS: "Transaksi sudah pernah diretur. Gunakan retur untuk sisanya.",
  RECEIVABLE_PAID:
    "Piutang transaksi ini sudah dibayar sebagian. Gunakan retur.",
  NOT_SAME_DAY:
    "Pembatalan hanya bisa di hari yang sama dengan penjualan.",
};

const CODE_MESSAGES: Record<string, string> = {
  RET01: "Retur melewati batas 5 hari kalender sejak tanggal penjualan.",
  RET02: "Kuantitas retur melebihi sisa kuantitas baris penjualan.",
  CSH02: "Saldo kas laci tidak cukup.",
  CSH03: "Buka kas terlebih dahulu.",
  APR01: "Persetujuan tidak ditemukan.",
  APR02: "Persetujuan sudah dipakai.",
  APR03: "Persetujuan sudah kedaluwarsa.",
  APR04: "Persetujuan tidak cocok dengan tindakan, objek, atau nominal.",
  SAL04:
    "Alasan pembatalan wajib diisi minimal 3 karakter dan maksimal 500 karakter.",
  SES02: "Sesi kasir tidak lagi aktif. Silakan mulai sesi kasir kembali.",
  SES03: "Sesi kasir telah kedaluwarsa. Silakan mulai sesi kasir kembali.",
  IDE01:
    "Kunci idempotensi sudah dipakai untuk permintaan berbeda. Muat ulang halaman lalu coba lagi.",
  AUTH1: "Sesi tidak valid. Silakan masuk kembali.",
  AUTH3: "Masukkan ulang password Anda.",
  AUTH2: "Anda tidak memiliki izin untuk tindakan ini.",
  MD02: "Data yang dikirim belum lengkap atau tidak valid.",
  MD03: "Data tidak ditemukan.",
};

/**
 * Petakan kode galat RPC ke pesan Indonesia yang sama dengan mockup.
 * Pesan server yang lebih spesifik dipertahankan untuk kode validasi
 * (MD02/MD03/AUTH2/RET04) dan RET03 selain kasus penjualan tidak POSTED.
 */
export function describeSaleReturnError(
  code: string | undefined,
  rawMessage: string,
  details?: Record<string, unknown>,
): string | null {
  if (code === "SAL02") {
    const reason = details?.reason;
    if (typeof reason === "string" && SAL02_REASON_MESSAGES[reason]) {
      return SAL02_REASON_MESSAGES[reason];
    }
    return rawMessage || "Penjualan tidak dapat dibatalkan.";
  }
  if (code === "RET03") {
    if (/tidak berstatus POSTED/i.test(rawMessage)) {
      return "Penjualan sudah dibatalkan, tidak dapat diretur.";
    }
    return rawMessage || "Penjualan tidak dapat diretur.";
  }
  if (code === "RET04") {
    return rawMessage || "Data retur tidak valid.";
  }
  if (code && CODE_MESSAGES[code]) {
    if (code === "MD02" || code === "MD03" || code === "AUTH2") {
      return rawMessage || CODE_MESSAGES[code];
    }
    return CODE_MESSAGES[code];
  }
  return rawMessage || null;
}

function unwrap<T>(
  data: unknown,
  error: { code?: string; message?: string } | null,
  fallback: string,
): T {
  const parsed: ParsedRpc<T> = parseRpcResponse<T>(data, error, fallback);
  if (!parsed.ok) {
    throw new SaleReturnServiceError(
      describeSaleReturnError(parsed.code, parsed.message, parsed.details) ??
        parsed.message ??
        fallback,
      parsed.code,
      parsed.details,
    );
  }
  return parsed.data;
}

function cashierArgs(params?: CashierSessionParams | null) {
  return {
    p_cashier_session_id: params?.cashierSessionId ?? null,
    p_epoch: params?.epoch == null ? null : String(params.epoch),
  };
}

function quantityText(value: unknown, field: string): string {
  if (typeof value !== "number" && typeof value !== "string") {
    throw new RpcFormatError(field);
  }
  if (typeof value === "number" && !Number.isFinite(value)) {
    throw new RpcFormatError(field);
  }
  const raw = String(value).trim();
  if (!/^-?\d+(?:\.\d+)?$/.test(raw)) throw new RpcFormatError(field);
  const negative = raw.startsWith("-");
  const unsigned = negative ? raw.slice(1) : raw;
  const [wholeRaw, fractionRaw = ""] = unsigned.split(".");
  const whole = wholeRaw.replace(/^0+(?=\d)/, "");
  const fraction = fractionRaw.replace(/0+$/, "");
  const isZero = whole === "0" && fraction === "";
  const sign = negative && !isZero ? "-" : "";
  return `${sign}${whole}${fraction ? `.${fraction}` : ""}`;
}

function reqQuantity(record: Record<string, unknown>, key: string): string {
  return quantityText(record[key], key);
}

/**
 * Harga efektif per unit dihitung server sebagai `line_net / quantity`
 * (NUMERIC), sehingga dapat berupa pecahan. Tampilan Rupiah memakai
 * pembulatan terdekat ke bilangan bulat; angka refund tetap dari server.
 */
function moneyRoundedText(value: unknown, field: string): string {
  let raw: string;
  if (typeof value === "number") {
    if (!Number.isFinite(value)) throw new RpcFormatError(field);
    raw = value.toString();
  } else if (typeof value === "string") {
    raw = value.trim();
  } else {
    throw new RpcFormatError(field);
  }
  const match = /^(-?)(\d+)(?:\.(\d+))?(?:e([+-]?\d+))?$/i.exec(raw);
  if (!match) throw new RpcFormatError(field);
  const negative = match[1] === "-";
  let digits = `${match[2]}${match[3] ?? ""}`;
  let pointPos = match[2].length + Number(match[4] ?? 0);
  if (pointPos <= 0) {
    digits = `${"0".repeat(1 - pointPos)}${digits}`;
    pointPos = 1;
  }
  let whole: bigint;
  if (pointPos < digits.length) {
    whole = BigInt(digits.slice(0, pointPos));
    if ((digits[pointPos] ?? "0") >= "5") whole += 1n;
  } else {
    whole = BigInt(digits.padEnd(pointPos, "0"));
  }
  if (whole === 0n) return "0";
  return negative ? `-${whole}` : whole.toString();
}

export type SaleReturnCondition = "SELLABLE" | "UNSELLABLE";
export type SaleRefundMethod = "CASH" | "TRANSFER";

function parseCondition(value: unknown, field: string): SaleReturnCondition {
  if (value !== "SELLABLE" && value !== "UNSELLABLE") {
    throw new RpcFormatError(field);
  }
  return value;
}

function parseRefundMethod(value: unknown, field: string): SaleRefundMethod {
  if (value !== "CASH" && value !== "TRANSFER") {
    throw new RpcFormatError(field);
  }
  return value;
}

/* -------------------------------------------------------------------------- */
/* sale_returnable_get                                                        */
/* -------------------------------------------------------------------------- */

export interface SaleReturnableItem {
  saleItemId: string;
  lineNo: number;
  productId: string;
  sku: string;
  productName: string;
  unitId: string;
  unitName: string;
  quantity: string;
  returnedQuantity: string;
  returnableQuantity: string;
  unitPriceEffective: string;
  eligible: boolean;
  reasonCode: string | null;
}

export interface SaleReturnableResult {
  saleId: string;
  saleNumber: string;
  soldAt: string;
  status: string;
  /** Tanggal ISO `YYYY-MM-DD` (DATE dari server). */
  returnDeadline: string;
  eligible: boolean;
  reasonCode: string | null;
  items: SaleReturnableItem[];
}

export async function saleReturnableGet(
  saleId: string,
  cashierSession?: CashierSessionParams | null,
): Promise<SaleReturnableResult> {
  const { data, error } = await supabase.rpc("sale_returnable_get", {
    p_sale_id: saleId,
    ...cashierArgs(cashierSession),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat data barang yang dapat diretur."),
    "data retur",
  );
  return {
    saleId: reqString(record, "sale_id"),
    saleNumber: reqString(record, "sale_number"),
    soldAt: reqString(record, "sold_at"),
    status: reqString(record, "status"),
    returnDeadline: reqString(record, "return_deadline"),
    eligible: reqBoolean(record, "eligible"),
    reasonCode: optString(record, "reason_code"),
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "baris retur");
      return {
        saleItemId: reqString(item, "sale_item_id"),
        lineNo: reqCount(item, "line_no"),
        productId: reqString(item, "product_id"),
        sku: reqString(item, "sku"),
        productName: reqString(item, "product_name"),
        unitId: reqString(item, "unit_id"),
        unitName: reqString(item, "unit_name"),
        quantity: reqQuantity(item, "quantity"),
        returnedQuantity: reqQuantity(item, "returned_quantity"),
        returnableQuantity: reqQuantity(item, "returnable_quantity"),
        unitPriceEffective: moneyRoundedText(
          item.unit_price_effective,
          "unit_price_effective",
        ),
        eligible: reqBoolean(item, "eligible"),
        reasonCode: optString(item, "reason_code"),
      };
    }),
  };
}

/* -------------------------------------------------------------------------- */
/* sale_return_preview                                                        */
/* -------------------------------------------------------------------------- */

export interface SaleReturnItemInput {
  saleItemId: string;
  quantity: string;
  condition: SaleReturnCondition;
}

function itemsPayload(items: SaleReturnItemInput[]) {
  return items.map((item) => ({
    sale_item_id: item.saleItemId,
    quantity: item.quantity,
    condition: item.condition,
  }));
}

export interface SaleReturnApprovalRequired {
  action: "RETURN";
  /** Subjek JSON persis dari server (snake_case) untuk approval_grant. */
  subject: Record<string, unknown>;
  amount: string;
}

export interface SaleReturnPreviewItem {
  saleItemId: string;
  productId: string;
  sku: string;
  productName: string;
  unitId: string;
  unitName: string;
  quantity: string;
  baseQuantity: string;
  condition: SaleReturnCondition;
  refundAmount: string;
}

export interface SaleReturnPreviewResult {
  saleId: string;
  saleNumber: string;
  refundMethod: SaleRefundMethod;
  items: SaleReturnPreviewItem[];
  refundTotal: string;
  roundingRefunded: string;
  creditReduction: string;
  payoutAmount: string;
  receivableRemainingBefore: string;
  isFullReturn: boolean;
  cashSessionOpen: boolean;
  cashAvailableOk: boolean;
  approvalsRequired: SaleReturnApprovalRequired[];
  canSubmit: boolean;
}

function parseReturnApprovalRequired(value: unknown): SaleReturnApprovalRequired {
  const record = asRecord(value, "persetujuan yang diperlukan");
  const action = reqString(record, "action");
  if (action !== "RETURN") throw new RpcFormatError("action");
  return {
    action,
    subject: asRecord(record.subject, "subjek persetujuan"),
    amount: reqMoney(record, "amount"),
  };
}

export async function saleReturnPreview(input: {
  saleId: string;
  items: SaleReturnItemInput[];
  refundMethod: SaleRefundMethod;
  cashierSession?: CashierSessionParams | null;
}): Promise<SaleReturnPreviewResult> {
  const { data, error } = await supabase.rpc("sale_return_preview", {
    p_sale_id: input.saleId,
    p_items: itemsPayload(input.items),
    p_refund_method: input.refundMethod,
    ...cashierArgs(input.cashierSession),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat pratinjau retur."),
    "pratinjau retur",
  );
  return {
    saleId: reqString(record, "sale_id"),
    saleNumber: reqString(record, "sale_number"),
    refundMethod: parseRefundMethod(record.refund_method, "refund_method"),
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "baris pratinjau retur");
      return {
        saleItemId: reqString(item, "sale_item_id"),
        productId: reqString(item, "product_id"),
        sku: reqString(item, "sku"),
        productName: reqString(item, "product_name"),
        unitId: reqString(item, "unit_id"),
        unitName: reqString(item, "unit_name"),
        quantity: reqQuantity(item, "quantity"),
        baseQuantity: reqQuantity(item, "base_quantity"),
        condition: parseCondition(item.condition, "condition"),
        refundAmount: reqMoney(item, "refund_amount"),
      };
    }),
    refundTotal: reqMoney(record, "refund_total"),
    roundingRefunded: reqMoney(record, "rounding_refunded"),
    creditReduction: reqMoney(record, "credit_reduction"),
    payoutAmount: reqMoney(record, "payout_amount"),
    receivableRemainingBefore: reqMoney(record, "receivable_remaining_before"),
    isFullReturn: reqBoolean(record, "is_full_return"),
    cashSessionOpen: reqBoolean(record, "cash_session_open"),
    cashAvailableOk: reqBoolean(record, "cash_available_ok"),
    approvalsRequired: reqArray(record, "approvals_required").map(
      parseReturnApprovalRequired,
    ),
    canSubmit: reqBoolean(record, "can_submit"),
  };
}

/* -------------------------------------------------------------------------- */
/* sale_return_create                                                         */
/* -------------------------------------------------------------------------- */

export interface SaleReturnCreateAllocation {
  saleBatchAllocationId: string;
  originalBatchId: string;
  batchCode: string;
  expiresAt: string | null;
  quantity: string;
  unitCost: string;
}

/** Baris hasil retur yang terlihat oleh KASIR (tanpa HPP/loss/batch). */
export interface SaleReturnCashierItem {
  saleItemId: string;
  productId: string;
  quantity: string;
  condition: SaleReturnCondition;
  refundAmount: string;
}

/** Baris hasil retur untuk OWNER/ADMIN (dengan alokasi batch & kerugian). */
export interface SaleReturnManagerItem extends SaleReturnCashierItem {
  sku: string;
  productName: string;
  unitId: string;
  unitName: string;
  baseQuantity: string;
  lossAmount: string;
  allocations: SaleReturnCreateAllocation[];
}

export type SaleReturnCreateItem =
  | SaleReturnCashierItem
  | SaleReturnManagerItem;

export interface SaleReturnCreateResult {
  returnId: string;
  returnNumber: string;
  saleId: string;
  saleNumber: string;
  returnedAt: string;
  reason: string;
  refundMethod: SaleRefundMethod;
  refundTotal: string;
  creditReduction: string;
  payoutAmount: string;
  roundingRefunded: string;
  isFullReturn: boolean;
  /** Non-null hanya bila metode CASH dan payout_amount > 0. */
  cashSessionId: string | null;
  items: SaleReturnCreateItem[];
  /** Hanya dikirim server untuk OWNER/ADMIN; null untuk KASIR. */
  lossAmount: string | null;
}

function parseCreateAllocation(value: unknown): SaleReturnCreateAllocation {
  const record = asRecord(value, "alokasi batch");
  return {
    saleBatchAllocationId: reqString(record, "sale_batch_allocation_id"),
    originalBatchId: reqString(record, "original_batch_id"),
    batchCode: reqString(record, "batch_code"),
    expiresAt: optString(record, "expires_at"),
    quantity: reqQuantity(record, "quantity"),
    unitCost: reqMoney(record, "unit_cost"),
  };
}

function parseCreateItem(value: unknown): SaleReturnCreateItem {
  const record = asRecord(value, "baris retur");
  const base: SaleReturnCashierItem = {
    saleItemId: reqString(record, "sale_item_id"),
    productId: reqString(record, "product_id"),
    quantity: reqQuantity(record, "quantity"),
    condition: parseCondition(record.condition, "condition"),
    refundAmount: reqMoney(record, "refund_amount"),
  };
  if (!("loss_amount" in record) && !("allocations" in record)) {
    return base;
  }
  return {
    ...base,
    sku: reqString(record, "sku"),
    productName: reqString(record, "product_name"),
    unitId: reqString(record, "unit_id"),
    unitName: reqString(record, "unit_name"),
    baseQuantity: reqQuantity(record, "base_quantity"),
    lossAmount: reqMoney(record, "loss_amount"),
    allocations: reqArray(record, "allocations").map(parseCreateAllocation),
  };
}

export async function saleReturnCreate(input: {
  saleId: string;
  items: SaleReturnItemInput[];
  refundMethod: SaleRefundMethod;
  reason: string;
  approvalId: string | null;
  idempotencyKey: string;
  cashierSession?: CashierSessionParams | null;
}): Promise<SaleReturnCreateResult> {
  const { data, error } = await supabase.rpc("sale_return_create", {
    p_sale_id: input.saleId,
    p_items: itemsPayload(input.items),
    p_refund_method: input.refundMethod,
    p_reason: input.reason,
    p_approval_id: input.approvalId,
    p_idempotency_key: input.idempotencyKey,
    ...cashierArgs(input.cashierSession),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal menyimpan retur penjualan."),
    "retur penjualan",
  );
  return {
    returnId: reqString(record, "return_id"),
    returnNumber: reqString(record, "return_number"),
    saleId: reqString(record, "sale_id"),
    saleNumber: reqString(record, "sale_number"),
    returnedAt: reqString(record, "returned_at"),
    reason: reqString(record, "reason"),
    refundMethod: parseRefundMethod(record.refund_method, "refund_method"),
    refundTotal: reqMoney(record, "refund_total"),
    creditReduction: reqMoney(record, "credit_reduction"),
    payoutAmount: reqMoney(record, "payout_amount"),
    roundingRefunded: reqMoney(record, "rounding_refunded"),
    isFullReturn: reqBoolean(record, "is_full_return"),
    cashSessionId: optString(record, "cash_session_id"),
    items: reqArray(record, "items").map(parseCreateItem),
    lossAmount: "loss_amount" in record ? reqMoney(record, "loss_amount") : null,
  };
}

/* -------------------------------------------------------------------------- */
/* sale_return_get & sale_return_list                                         */
/* -------------------------------------------------------------------------- */

export interface SaleReturnGetAllocation {
  saleBatchAllocationId: string;
  originalBatchId: string;
  originalBatchCode: string;
  newBatchId: string;
  newBatchCode: string;
  newBatchStatus: string;
  quantity: string;
  unitCost: string;
  expiresAt: string | null;
}

/** Baris detail retur untuk KASIR (tanpa HPP/batch/kerugian). */
export interface SaleReturnGetCashierItem {
  saleItemId: string;
  productId: string;
  productName: string;
  quantity: string;
  condition: SaleReturnCondition;
  refundAmount: string;
}

/** Baris detail retur untuk OWNER/ADMIN (dengan alokasi batch & kerugian). */
export interface SaleReturnGetManagerItem extends SaleReturnGetCashierItem {
  sku: string;
  baseQuantity: string;
  lossAmount: string;
  allocations: SaleReturnGetAllocation[];
}

export type SaleReturnGetItem =
  | SaleReturnGetCashierItem
  | SaleReturnGetManagerItem;

export function isSaleReturnManagerItem(
  item: SaleReturnGetItem,
): item is SaleReturnGetManagerItem {
  return "allocations" in item;
}

export interface SaleReturnDetail {
  returnId: string;
  returnNumber: string;
  saleId: string;
  saleNumber: string;
  returnedAt: string;
  returnedBy: string;
  returnedByName: string;
  customerId: string | null;
  reason: string;
  refundMethod: SaleRefundMethod;
  refundTotal: string;
  creditReduction: string;
  payoutAmount: string;
  roundingRefunded: string;
  isFullReturn: boolean;
  items: SaleReturnGetItem[];
  /** Hanya dikirim server untuk OWNER/ADMIN; null untuk KASIR. */
  lossAmount: string | null;
}

function parseGetAllocation(value: unknown): SaleReturnGetAllocation {
  const record = asRecord(value, "alokasi batch");
  return {
    saleBatchAllocationId: reqString(record, "sale_batch_allocation_id"),
    originalBatchId: reqString(record, "original_batch_id"),
    originalBatchCode: reqString(record, "original_batch_code"),
    newBatchId: reqString(record, "new_batch_id"),
    newBatchCode: reqString(record, "new_batch_code"),
    newBatchStatus: reqString(record, "new_batch_status"),
    quantity: reqQuantity(record, "quantity"),
    unitCost: reqMoney(record, "unit_cost"),
    expiresAt: optString(record, "expires_at"),
  };
}

function parseGetItem(value: unknown): SaleReturnGetItem {
  const record = asRecord(value, "baris retur");
  const base: SaleReturnGetCashierItem = {
    saleItemId: reqString(record, "sale_item_id"),
    productId: reqString(record, "product_id"),
    productName: reqString(record, "product_name"),
    quantity: reqQuantity(record, "quantity"),
    condition: parseCondition(record.condition, "condition"),
    refundAmount: reqMoney(record, "refund_amount"),
  };
  if (!("loss_amount" in record) && !("allocations" in record)) {
    return base;
  }
  return {
    ...base,
    sku: reqString(record, "sku"),
    baseQuantity: reqQuantity(record, "base_quantity"),
    lossAmount: reqMoney(record, "loss_amount"),
    allocations: reqArray(record, "allocations").map(parseGetAllocation),
  };
}

export async function saleReturnGet(
  returnId: string,
  cashierSession?: CashierSessionParams | null,
): Promise<SaleReturnDetail> {
  const { data, error } = await supabase.rpc("sale_return_get", {
    p_return_id: returnId,
    ...cashierArgs(cashierSession),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat detail retur."),
    "detail retur",
  );
  return {
    returnId: reqString(record, "return_id"),
    returnNumber: reqString(record, "return_number"),
    saleId: reqString(record, "sale_id"),
    saleNumber: reqString(record, "sale_number"),
    returnedAt: reqString(record, "returned_at"),
    returnedBy: reqString(record, "returned_by"),
    returnedByName: reqString(record, "returned_by_name"),
    customerId: optString(record, "customer_id"),
    reason: reqString(record, "reason"),
    refundMethod: parseRefundMethod(record.refund_method, "refund_method"),
    refundTotal: reqMoney(record, "refund_total"),
    creditReduction: reqMoney(record, "credit_reduction"),
    payoutAmount: reqMoney(record, "payout_amount"),
    roundingRefunded: reqMoney(record, "rounding_refunded"),
    isFullReturn: reqBoolean(record, "is_full_return"),
    items: reqArray(record, "items").map(parseGetItem),
    lossAmount: "loss_amount" in record ? reqMoney(record, "loss_amount") : null,
  };
}

export interface SaleReturnListItem {
  returnId: string;
  returnNumber: string;
  saleId: string;
  saleNumber: string;
  returnedAt: string;
  returnedBy: string;
  returnedByName: string;
  refundMethod: SaleRefundMethod;
  refundTotal: string;
  creditReduction: string;
  payoutAmount: string;
  roundingRefunded: string;
  reason: string;
  /** Hanya dikirim server untuk OWNER/ADMIN; null untuk KASIR. */
  lossAmount: string | null;
}

export interface SaleReturnListPage {
  items: SaleReturnListItem[];
  total: number;
  limit: number;
  offset: number;
}

export async function saleReturnList(input?: {
  saleId?: string | null;
  from?: string | null;
  to?: string | null;
  limit?: number;
  offset?: number;
  cashierSession?: CashierSessionParams | null;
}): Promise<SaleReturnListPage> {
  const { data, error } = await supabase.rpc("sale_return_list", {
    p_sale_id: input?.saleId ?? null,
    p_from: input?.from ?? null,
    p_to: input?.to ?? null,
    p_limit: input?.limit ?? 50,
    p_offset: input?.offset ?? 0,
    ...cashierArgs(input?.cashierSession),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat daftar retur."),
    "daftar retur",
  );
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "retur");
      return {
        returnId: reqString(item, "return_id"),
        returnNumber: reqString(item, "return_number"),
        saleId: reqString(item, "sale_id"),
        saleNumber: reqString(item, "sale_number"),
        returnedAt: reqString(item, "returned_at"),
        returnedBy: reqString(item, "returned_by"),
        returnedByName: reqString(item, "returned_by_name"),
        refundMethod: parseRefundMethod(item.refund_method, "refund_method"),
        refundTotal: reqMoney(item, "refund_total"),
        creditReduction: reqMoney(item, "credit_reduction"),
        payoutAmount: reqMoney(item, "payout_amount"),
        roundingRefunded: reqMoney(item, "rounding_refunded"),
        reason: reqString(item, "reason"),
        lossAmount:
          "loss_amount" in item ? reqMoney(item, "loss_amount") : null,
      };
    }),
    total: reqCount(record, "total"),
    limit: reqCount(record, "limit"),
    offset: reqCount(record, "offset"),
  };
}

/* -------------------------------------------------------------------------- */
/* sale_void_preview                                                          */
/* -------------------------------------------------------------------------- */

export interface SaleVoidApprovalRequired {
  action: "VOID_CORRECTION";
  /** Subjek JSON persis dari server (snake_case) untuk approval_grant. */
  subject: Record<string, unknown>;
  amount: string;
}

export interface SaleVoidPreviewResult {
  saleId: string;
  saleNumber: string;
  soldAt: string;
  status: string;
  totalFinal: string;
  cashRefund: string;
  nonCashRefund: { qris: string; transfer: string };
  nonCashRefundTotal: string;
  creditCancelled: string;
  cashSessionOpen: boolean;
  cashAvailableOk: boolean;
  approvalsRequired: SaleVoidApprovalRequired[];
  canVoid: boolean;
  /** null | "CSH02" | "CSH03" (hanya bila cash_refund > 0). */
  reason: string | null;
}

function parseVoidApprovalRequired(value: unknown): SaleVoidApprovalRequired {
  const record = asRecord(value, "persetujuan yang diperlukan");
  const action = reqString(record, "action");
  if (action !== "VOID_CORRECTION") throw new RpcFormatError("action");
  return {
    action,
    subject: asRecord(record.subject, "subjek persetujuan"),
    amount: reqMoney(record, "amount"),
  };
}

export async function saleVoidPreview(
  saleId: string,
  cashierSession?: CashierSessionParams | null,
): Promise<SaleVoidPreviewResult> {
  const { data, error } = await supabase.rpc("sale_void_preview", {
    p_sale_id: saleId,
    ...cashierArgs(cashierSession),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat pratinjau pembatalan."),
    "pratinjau pembatalan",
  );
  const nonCash = asRecord(record.non_cash_refund, "non_cash_refund");
  return {
    saleId: reqString(record, "sale_id"),
    saleNumber: reqString(record, "sale_number"),
    soldAt: reqString(record, "sold_at"),
    status: reqString(record, "status"),
    totalFinal: reqMoney(record, "total_final"),
    cashRefund: reqMoney(record, "cash_refund"),
    nonCashRefund: {
      qris: reqMoney(nonCash, "qris"),
      transfer: reqMoney(nonCash, "transfer"),
    },
    nonCashRefundTotal: reqMoney(record, "non_cash_refund_total"),
    creditCancelled: reqMoney(record, "credit_cancelled"),
    cashSessionOpen: reqBoolean(record, "cash_session_open"),
    cashAvailableOk: reqBoolean(record, "cash_available_ok"),
    approvalsRequired: reqArray(record, "approvals_required").map(
      parseVoidApprovalRequired,
    ),
    canVoid: reqBoolean(record, "can_void"),
    reason: optString(record, "reason"),
  };
}

/* -------------------------------------------------------------------------- */
/* sale_void                                                                  */
/* -------------------------------------------------------------------------- */

export interface SaleVoidResult {
  voidId: string;
  voidNumber: string;
  saleId: string;
  saleNumber: string;
  voidedAt: string;
  voidedBy: string;
  reason: string;
  totalFinal: string;
  cashRefund: string;
  nonCashRefund: string;
  nonCashRefundQris: string;
  nonCashRefundTransfer: string;
  creditCancelled: string;
  /** Non-null hanya bila cash_refund > 0. */
  cashSessionId: string | null;
  hasApproval: boolean;
}

function parseVoidCommon(record: Record<string, unknown>) {
  return {
    voidId: reqString(record, "void_id"),
    voidNumber: reqString(record, "void_number"),
    saleId: reqString(record, "sale_id"),
    saleNumber: reqString(record, "sale_number"),
    voidedAt: reqString(record, "voided_at"),
    voidedBy: reqString(record, "voided_by"),
    reason: reqString(record, "reason"),
    totalFinal: reqMoney(record, "total_final"),
    cashRefund: reqMoney(record, "cash_refund"),
    nonCashRefund: reqMoney(record, "non_cash_refund"),
    nonCashRefundQris: reqMoney(record, "non_cash_refund_qris"),
    nonCashRefundTransfer: reqMoney(record, "non_cash_refund_transfer"),
    creditCancelled: reqMoney(record, "credit_cancelled"),
    cashSessionId: optString(record, "cash_session_id"),
    hasApproval: reqBoolean(record, "has_approval"),
  };
}

export async function saleVoid(input: {
  saleId: string;
  reason: string;
  approvalId: string | null;
  idempotencyKey: string;
  cashierSession?: CashierSessionParams | null;
}): Promise<SaleVoidResult> {
  const { data, error } = await supabase.rpc("sale_void", {
    p_sale_id: input.saleId,
    p_reason: input.reason,
    p_approval_id: input.approvalId,
    p_idempotency_key: input.idempotencyKey,
    ...cashierArgs(input.cashierSession),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal membatalkan transaksi."),
    "pembatalan transaksi",
  );
  return parseVoidCommon(record);
}

/* -------------------------------------------------------------------------- */
/* sale_void_get & sale_void_list                                             */
/* -------------------------------------------------------------------------- */

export interface SaleVoidDetail extends SaleVoidResult {
  soldAt: string;
  voidedByName: string;
}

export async function saleVoidGet(
  voidId: string,
  cashierSession?: CashierSessionParams | null,
): Promise<SaleVoidDetail> {
  const { data, error } = await supabase.rpc("sale_void_get", {
    p_void_id: voidId,
    ...cashierArgs(cashierSession),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat detail pembatalan."),
    "detail pembatalan",
  );
  return {
    ...parseVoidCommon(record),
    soldAt: reqString(record, "sold_at"),
    voidedByName: reqString(record, "voided_by_name"),
  };
}

export interface SaleVoidListItem {
  voidId: string;
  voidNumber: string;
  saleId: string;
  saleNumber: string;
  voidedAt: string;
  voidedBy: string;
  voidedByName: string;
  reason: string;
  totalFinal: string;
  cashRefund: string;
  nonCashRefund: string;
  nonCashRefundQris: string;
  nonCashRefundTransfer: string;
  creditCancelled: string;
  cashSessionId: string | null;
  hasApproval: boolean;
}

export interface SaleVoidListPage {
  items: SaleVoidListItem[];
  total: number;
  limit: number;
  offset: number;
}

export async function saleVoidList(input?: {
  saleId?: string | null;
  from?: string | null;
  to?: string | null;
  limit?: number;
  offset?: number;
  cashierSession?: CashierSessionParams | null;
}): Promise<SaleVoidListPage> {
  const { data, error } = await supabase.rpc("sale_void_list", {
    p_sale_id: input?.saleId ?? null,
    p_from: input?.from ?? null,
    p_to: input?.to ?? null,
    p_limit: input?.limit ?? 50,
    p_offset: input?.offset ?? 0,
    ...cashierArgs(input?.cashierSession),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat daftar pembatalan."),
    "daftar pembatalan",
  );
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "pembatalan");
      return {
        ...parseVoidCommon(item),
        voidedByName: reqString(item, "voided_by_name"),
      };
    }),
    total: reqCount(record, "total"),
    limit: reqCount(record, "limit"),
    offset: reqCount(record, "offset"),
  };
}
