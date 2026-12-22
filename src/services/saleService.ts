import { supabase } from "../lib/supabase";
import {
  asRecord,
  optMoney,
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
 * Layanan transaksi penjualan (Tahap 7c-1/7c-2 + 7d kredit): pratinjau,
 * checkout, detail, dan daftar penjualan. Nominal BIGINT dinormalkan ke
 * string bilangan bulat. Sesi kasir perangkat dikirim pemanggil (KASIR)
 * atau null (OWNER/ADMIN).
 */
export class SaleServiceError extends Error {
  readonly code?: string;
  readonly details?: Record<string, unknown>;

  constructor(
    message: string,
    code?: string,
    details?: Record<string, unknown>,
  ) {
    super(message);
    this.name = "SaleServiceError";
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
    throw new SaleServiceError(parsed.message, parsed.code, parsed.details);
  }
  return parsed.data;
}

export interface CashierSessionParams {
  cashierSessionId: string | null;
  epoch: number | string | null;
}

function cashierArgs(
  params?: CashierSessionParams | null,
): Record<string, string> {
  // Kunci sesi kasir perangkat dihilangkan (bukan null) bila tidak ada,
  // mis. OWNER/ADMIN yang tidak memakai sesi kasir perangkat.
  if (
    !params ||
    params.cashierSessionId === null ||
    params.cashierSessionId === undefined ||
    params.epoch === null ||
    params.epoch === undefined ||
    params.cashierSessionId === "" ||
    params.epoch === ""
  ) {
    return {};
  }
  return {
    p_cashier_session_id: String(params.cashierSessionId),
    p_epoch: String(params.epoch),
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

function optBoolean(
  record: Record<string, unknown>,
  key: string,
): boolean | null {
  const value = record[key];
  if (value === null || value === undefined) return null;
  if (typeof value !== "boolean") throw new RpcFormatError(key);
  return value;
}

/**
 * Nilai uang untuk parameter JSONB yang divalidasi server sebagai JSON number
 * (`jsonb_typeof(...) = 'number'`). Selalu mengembalikan angka 0 untuk kosong.
 */
function rpcMoneyNumber(
  value: string | number | null | undefined,
  field: string,
): number {
  if (value === null || value === undefined) return 0;
  const raw = typeof value === "number" ? String(value) : value.trim();
  if (raw === "") return 0;
  if (!/^\d{1,18}$/.test(raw)) {
    throw new SaleServiceError(
      `Nominal ${field} harus bilangan bulat Rupiah >= 0.`,
      "MD02",
    );
  }
  const parsed = Number(raw);
  if (!Number.isSafeInteger(parsed)) {
    throw new SaleServiceError(
      `Nominal ${field} terlalu besar.`,
      "MD02",
    );
  }
  return parsed;
}

export interface SaleLinePreview {
  productId: string;
  productName: string;
  sku: string;
  unitId: string;
  unitCode: string;
  unitName: string;
  quantity: string;
  baseQuantity: string;
  useWholesale: boolean;
  priceSource: "NORMAL" | "WHOLESALE" | "CUSTOMER" | null;
  unitPrice: string | null;
  lineSubtotal: string | null;
  discountAmount: string;
  lineNet: string | null;
  belowCost: boolean | null;
  storeAvailableBaseQuantity: string;
  issues: Array<{ code: string; message: string }>;
}

export interface SalePreviewPayment {
  cashReceived: string;
  qris: string;
  transfer: string;
  credit: string | null;
  nonCash: string;
  totalFinal: string;
  rounding: string;
  cashDue: string;
  change: string;
  paymentValid: boolean | null;
  paymentIssue: { code: string; message: string } | null;
}

export interface SaleApprovalRequired {
  action: "DISCOUNT" | "BELOW_COST_SALE";
  /** Subjek JSON persis dari server (snake_case) untuk approval_grant. */
  subject: Record<string, unknown>;
  amount: string;
}

export interface SalePreviewResult {
  customerId: string | null;
  lines: SaleLinePreview[];
  subtotal: string;
  discountTotal: string;
  totalExact: string;
  totalIfCash: string;
  roundingIfCash: string;
  /** Hanya dikirim server saat p_payment NULL; saat payment dikirim nilainya ada di payment. */
  totalFinal: string | null;
  rounding: string | null;
  payment: SalePreviewPayment | null;
  canCheckout: boolean;
  cashSessionOpen: boolean;
  needsCashSession: boolean;
  approvalsRequired: SaleApprovalRequired[];
}

export async function salePreview(input: {
  lines: Array<{
    productId: string;
    unitId: string;
    quantity: string;
    useWholesale: boolean;
    discountAmount: string;
  }>;
  customerId: string | null;
  payment: {
    cashReceived?: string | number | null;
    qris?: string | number | null;
    transfer?: string | number | null;
    credit?: string | number | null;
  } | null;
  cashierSession?: CashierSessionParams | null;
}): Promise<SalePreviewResult> {
  const { data, error } = await supabase.rpc("sale_preview", {
    p_lines: input.lines.map((line) => ({
      product_id: line.productId,
      unit_id: line.unitId,
      quantity: line.quantity,
      use_wholesale: line.useWholesale,
      discount_amount: rpcMoneyNumber(line.discountAmount, "discount_amount"),
    })),
    p_customer_id: input.customerId,
    p_payment: input.payment
      ? {
          cash_received: rpcMoneyNumber(
            input.payment.cashReceived,
            "cash_received",
          ),
          qris: rpcMoneyNumber(input.payment.qris, "qris"),
          transfer: rpcMoneyNumber(input.payment.transfer, "transfer"),
          credit: rpcMoneyNumber(input.payment.credit, "credit"),
        }
      : null,
    ...cashierArgs(input.cashierSession),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal menampilkan pratinjau penjualan."),
    "pratinjau penjualan",
  );
  return parseSalePreview(record);
}

function parseSalePreview(record: Record<string, unknown>): SalePreviewResult {
  return {
    customerId: optString(record, "customer_id"),
    lines: reqArray(record, "lines").map(parseSaleLinePreview),
    subtotal: reqMoney(record, "subtotal"),
    discountTotal: reqMoney(record, "discount_total"),
    totalExact: reqMoney(record, "total_exact"),
    totalIfCash: reqMoney(record, "total_if_cash"),
    roundingIfCash: reqMoney(record, "rounding_if_cash"),
    totalFinal: optMoney(record, "total_final"),
    rounding: optMoney(record, "rounding"),
    payment:
      record.payment === null || record.payment === undefined
        ? null
        : parseSalePreviewPayment(asRecord(record.payment, "payment")),
    canCheckout: reqBoolean(record, "can_checkout"),
    cashSessionOpen: reqBoolean(record, "cash_session_open"),
    needsCashSession: reqBoolean(record, "needs_cash_session"),
    approvalsRequired: reqArray(record, "approvals_required").map(
      parseSaleApprovalRequired,
    ),
  };
}

function parseSaleLinePreview(value: unknown): SaleLinePreview {
  const record = asRecord(value, "baris pratinjau");
  return {
    productId: reqString(record, "product_id"),
    productName: reqString(record, "product_name"),
    sku: reqString(record, "sku"),
    unitId: reqString(record, "unit_id"),
    unitCode: reqString(record, "unit_code"),
    unitName: reqString(record, "unit_name"),
    quantity: reqQuantity(record, "quantity"),
    baseQuantity: reqQuantity(record, "base_quantity"),
    useWholesale: reqBoolean(record, "use_wholesale"),
    priceSource: optString(record, "price_source") as
      | "NORMAL"
      | "WHOLESALE"
      | "CUSTOMER"
      | null,
    unitPrice: optMoney(record, "unit_price"),
    lineSubtotal: optMoney(record, "line_subtotal"),
    discountAmount: reqMoney(record, "discount_amount"),
    lineNet: optMoney(record, "line_net"),
    belowCost: optBoolean(record, "below_cost"),
    storeAvailableBaseQuantity: reqQuantity(
      record,
      "store_available_base_quantity",
    ),
    issues: reqArray(record, "issues").map((issue) => {
      const ir = asRecord(issue, "masalah baris");
      return {
        code: reqString(ir, "code"),
        message: reqString(ir, "message"),
      };
    }),
  };
}

function parseSalePreviewPayment(
  record: Record<string, unknown>,
): SalePreviewPayment {
  return {
    cashReceived: reqMoney(record, "cash_received"),
    qris: reqMoney(record, "qris"),
    transfer: reqMoney(record, "transfer"),
    credit: optMoney(record, "credit"),
    nonCash: reqMoney(record, "non_cash"),
    totalFinal: reqMoney(record, "total_final"),
    rounding: reqMoney(record, "rounding"),
    cashDue: reqMoney(record, "cash_due"),
    change: reqMoney(record, "change"),
    paymentValid: optBoolean(record, "payment_valid"),
    paymentIssue:
      record.payment_issue === null || record.payment_issue === undefined
        ? null
        : (() => {
            const pr = asRecord(record.payment_issue, "masalah pembayaran");
            return {
              code: reqString(pr, "code"),
              message: reqString(pr, "message"),
            };
          })(),
  };
}

function parseSaleApprovalRequired(value: unknown): SaleApprovalRequired {
  const record = asRecord(value, "persetujuan yang diperlukan");
  const action = reqString(record, "action");
  if (action !== "DISCOUNT" && action !== "BELOW_COST_SALE") {
    throw new RpcFormatError("action");
  }
  return {
    action,
    subject: asRecord(record.subject, "subjek persetujuan"),
    amount: reqMoney(record, "amount"),
  };
}

export interface SaleCreateInput {
  lines: Array<{
    productId: string;
    unitId: string;
    quantity: string;
    useWholesale: boolean;
    discountAmount: string;
  }>;
  customerId: string | null;
  payment: {
    cashReceived: string | number;
    qris: string | number;
    transfer: string | number;
    credit: string | number;
  };
  approvals: {
    discountApprovalId: string | null;
    belowCostApprovalId: string | null;
  };
  idempotencyKey: string;
  cashierSession?: CashierSessionParams | null;
}

export interface SaleCreateResult {
  saleId: string;
  saleNumber: string;
  soldAt: string;
  totalExact: string;
  roundingAmount: string;
  totalFinal: string;
  cashReceived: string;
  cashDue: string;
  changeGiven: string;
  qrisAmount: string;
  transferAmount: string;
  creditAmount: string;
  lines: Array<{
    productId: string;
    productName: string;
    quantity: string;
    unitPrice: string;
    lineNet: string;
  }>;
  idempotencyKey: string;
}

export async function saleCreate(
  input: SaleCreateInput,
): Promise<SaleCreateResult> {
  const pApprovals: Record<string, string> = {};
  if (
    typeof input.approvals.discountApprovalId === "string" &&
    input.approvals.discountApprovalId !== ""
  ) {
    pApprovals.discount_approval_id = input.approvals.discountApprovalId;
  }
  if (
    typeof input.approvals.belowCostApprovalId === "string" &&
    input.approvals.belowCostApprovalId !== ""
  ) {
    pApprovals.below_cost_approval_id = input.approvals.belowCostApprovalId;
  }
  const { data, error } = await supabase.rpc("sale_create", {
    p_lines: input.lines.map((line) => ({
      product_id: line.productId,
      unit_id: line.unitId,
      quantity: line.quantity,
      use_wholesale: line.useWholesale,
      discount_amount: rpcMoneyNumber(line.discountAmount, "discount_amount"),
    })),
    p_customer_id: input.customerId,
    p_payment: {
      cash_received: rpcMoneyNumber(
        input.payment.cashReceived,
        "cash_received",
      ),
      qris: rpcMoneyNumber(input.payment.qris, "qris"),
      transfer: rpcMoneyNumber(input.payment.transfer, "transfer"),
      credit: rpcMoneyNumber(input.payment.credit, "credit"),
    },
    p_approvals: pApprovals,
    p_idempotency_key: input.idempotencyKey,
    ...cashierArgs(input.cashierSession),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal menyimpan transaksi penjualan."),
    "transaksi penjualan",
  );
  return {
    saleId: reqString(record, "sale_id"),
    saleNumber: reqString(record, "sale_number"),
    soldAt: reqString(record, "sold_at"),
    totalExact: reqMoney(record, "total_exact"),
    roundingAmount: reqMoney(record, "rounding_amount"),
    totalFinal: reqMoney(record, "total_final"),
    cashReceived: reqMoney(record, "cash_received"),
    cashDue: reqMoney(record, "cash_due"),
    changeGiven: reqMoney(record, "change_given"),
    qrisAmount: reqMoney(record, "qris_amount"),
    transferAmount: reqMoney(record, "transfer_amount"),
    creditAmount: reqMoney(record, "credit_amount"),
    lines: reqArray(record, "lines").map((value) => {
      const lr = asRecord(value, "baris hasil");
      return {
        productId: reqString(lr, "product_id"),
        productName: reqString(lr, "product_name"),
        quantity: reqQuantity(lr, "quantity"),
        unitPrice: reqMoney(lr, "unit_price"),
        lineNet: reqMoney(lr, "line_net"),
      };
    }),
    idempotencyKey: reqString(record, "idempotency_key"),
  };
}

export type SaleReturnStatus = "NONE" | "PARTIAL" | "FULL";

export interface SaleDetail {
  saleId: string;
  saleNumber: string;
  soldAt: string;
  /** POSTED / VOIDED. */
  status: string;
  voidNumber: string | null;
  voidedAt: string | null;
  voidReason: string | null;
  voidedBy: string | null;
  voidedByName: string | null;
  returnStatus: SaleReturnStatus;
  cashierUserId: string;
  cashierUserName: string;
  cashSessionId: string | null;
  customerId: string | null;
  customerName: string | null;
  subtotal: string;
  discountTotal: string;
  totalExact: string;
  roundingAmount: string;
  totalFinal: string;
  cashReceived: string;
  cashDue: string;
  changeGiven: string;
  qrisAmount: string;
  transferAmount: string;
  creditAmount: string;
  receivableId: string | null;
  receivableRemaining: string | null;
  receivableStatus: string | null;
  hasDiscount: boolean;
  hasBelowCost: boolean;
  grossProfit: string | null;
  payments: Array<{ method: string; amount: string }>;
  lines: Array<{
    lineNo: number;
    productId: string;
    sku: string;
    productName: string;
    unitId: string;
    quantity: string;
    baseQuantity: string;
    returnedQuantity: string;
    priceSource: string;
    unitPrice: string;
    lineSubtotal: string;
    discountAmount: string;
    lineNet: string;
    cogsAmount: string | null;
    grossProfit: string | null;
    belowCost: boolean | null;
    allocations: Array<{
      batchId: string;
      batchCode: string;
      quantity: string;
      unitCost: string;
    }>;
  }>;
}

export async function saleGet(saleId: string): Promise<SaleDetail> {
  const { data, error } = await supabase.rpc("sale_get", {
    p_sale_id: saleId,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat detail penjualan."),
    "detail penjualan",
  );
  return parseSaleDetail(record);
}

function parseReturnStatus(
  record: Record<string, unknown>,
): SaleReturnStatus {
  const value = record.return_status;
  if (value !== "NONE" && value !== "PARTIAL" && value !== "FULL") {
    throw new RpcFormatError("return_status");
  }
  return value;
}

function parseSaleDetail(record: Record<string, unknown>): SaleDetail {
  return {
    saleId: reqString(record, "sale_id"),
    saleNumber: reqString(record, "sale_number"),
    soldAt: reqString(record, "sold_at"),
    status: reqString(record, "status"),
    voidNumber: optString(record, "void_number"),
    voidedAt: optString(record, "voided_at"),
    voidReason: optString(record, "void_reason"),
    voidedBy: optString(record, "voided_by"),
    voidedByName: optString(record, "voided_by_name"),
    returnStatus: parseReturnStatus(record),
    cashierUserId: reqString(record, "cashier_user_id"),
    cashierUserName: reqString(record, "cashier_user_name"),
    cashSessionId: optString(record, "cash_session_id"),
    customerId: optString(record, "customer_id"),
    customerName: optString(record, "customer_name"),
    subtotal: reqMoney(record, "subtotal"),
    discountTotal: reqMoney(record, "discount_total"),
    totalExact: reqMoney(record, "total_exact"),
    roundingAmount: reqMoney(record, "rounding_amount"),
    totalFinal: reqMoney(record, "total_final"),
    cashReceived: reqMoney(record, "cash_received"),
    cashDue: reqMoney(record, "cash_due"),
    changeGiven: reqMoney(record, "change_given"),
    qrisAmount: reqMoney(record, "qris_amount"),
    transferAmount: reqMoney(record, "transfer_amount"),
    creditAmount: reqMoney(record, "credit_amount"),
    receivableId: optString(record, "receivable_id"),
    receivableRemaining: optMoney(record, "receivable_remaining"),
    receivableStatus: optString(record, "receivable_status"),
    hasDiscount: reqBoolean(record, "has_discount"),
    hasBelowCost: reqBoolean(record, "has_below_cost"),
    grossProfit: optMoney(record, "gross_profit"),
    payments: reqArray(record, "payments").map((value) => {
      const pr = asRecord(value, "pembayaran");
      return {
        method: reqString(pr, "method"),
        amount: reqMoney(pr, "amount"),
      };
    }),
    lines: reqArray(record, "lines").map((value) => {
      const lr = asRecord(value, "baris penjualan");
      return {
        lineNo: reqCount(lr, "line_no"),
        productId: reqString(lr, "product_id"),
        sku: reqString(lr, "sku"),
        productName: reqString(lr, "product_name"),
        unitId: reqString(lr, "unit_id"),
        quantity: reqQuantity(lr, "quantity"),
        baseQuantity: reqQuantity(lr, "base_quantity"),
        returnedQuantity: reqQuantity(lr, "returned_quantity"),
        priceSource: reqString(lr, "price_source"),
        unitPrice: reqMoney(lr, "unit_price"),
        lineSubtotal: reqMoney(lr, "line_subtotal"),
        discountAmount: reqMoney(lr, "discount_amount"),
        lineNet: reqMoney(lr, "line_net"),
        cogsAmount: optMoney(lr, "cogs_amount"),
        grossProfit: optMoney(lr, "gross_profit"),
        belowCost: optBoolean(lr, "below_cost"),
        allocations:
          lr.allocations === null || lr.allocations === undefined
            ? []
            : reqArray(lr, "allocations").map((alloc) => {
                const ar = asRecord(alloc, "alokasi batch");
                return {
                  batchId: reqString(ar, "batch_id"),
                  batchCode: reqString(ar, "batch_code"),
                  quantity: reqQuantity(ar, "quantity"),
                  unitCost: reqMoney(ar, "unit_cost"),
                };
              }),
      };
    }),
  };
}

export interface SaleListItem {
  saleId: string;
  saleNumber: string;
  soldAt: string;
  /** POSTED / VOIDED. */
  status: string;
  voidNumber: string | null;
  voidedAt: string | null;
  voidReason: string | null;
  voidedBy: string | null;
  voidedByName: string | null;
  returnStatus: SaleReturnStatus;
  /** Jumlah refund retur kumulatif; null bila belum ada retur. */
  returnedTotalAmount: string | null;
  cashierUserId: string;
  cashierUserName: string;
  cashSessionId: string | null;
  customerId: string | null;
  customerName: string | null;
  totalExact: string;
  roundingAmount: string;
  totalFinal: string;
  creditAmount: string;
  receivableRemaining: string | null;
  hasDiscount: boolean;
  hasBelowCost: boolean;
  cogsAmount: string | null;
  grossProfit: string | null;
  /** Rincian pembayaran opsional bila RPC menyediakannya. */
  cashAmount: string | null;
  qrisAmount: string | null;
  transferAmount: string | null;
}

export interface SaleListPage {
  items: SaleListItem[];
  total: number;
  limit: number;
  offset: number;
}

export async function saleList(input?: {
  from?: string | null;
  to?: string | null;
  customerId?: string | null;
  cashierUserId?: string | null;
  limit?: number;
  offset?: number;
}): Promise<SaleListPage> {
  const { data, error } = await supabase.rpc("sale_list", {
    p_from: input?.from ?? null,
    p_to: input?.to ?? null,
    p_customer_id: input?.customerId ?? null,
    p_cashier_user_id: input?.cashierUserId ?? null,
    p_limit: input?.limit ?? 50,
    p_offset: input?.offset ?? 0,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat daftar penjualan."),
    "daftar penjualan",
  );
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "penjualan daftar");
      return {
        saleId: reqString(item, "sale_id"),
        saleNumber: reqString(item, "sale_number"),
        soldAt: reqString(item, "sold_at"),
        status: reqString(item, "status"),
        voidNumber: optString(item, "void_number"),
        voidedAt: optString(item, "voided_at"),
        voidReason: optString(item, "void_reason"),
        voidedBy: optString(item, "voided_by"),
        voidedByName: optString(item, "voided_by_name"),
        returnStatus: parseReturnStatus(item),
        returnedTotalAmount: optMoney(item, "returned_total_amount"),
        cashierUserId: reqString(item, "cashier_user_id"),
        cashierUserName: reqString(item, "cashier_user_name"),
        cashSessionId: optString(item, "cash_session_id"),
        customerId: optString(item, "customer_id"),
        customerName: optString(item, "customer_name"),
        totalExact: reqMoney(item, "total_exact"),
        roundingAmount: reqMoney(item, "rounding_amount"),
        totalFinal: reqMoney(item, "total_final"),
        creditAmount: reqMoney(item, "credit_amount"),
        receivableRemaining: optMoney(item, "receivable_remaining"),
        hasDiscount: reqBoolean(item, "has_discount"),
        hasBelowCost: reqBoolean(item, "has_below_cost"),
        cogsAmount: optMoney(item, "cogs_amount"),
        grossProfit: optMoney(item, "gross_profit"),
        cashAmount: optMoney(item, "cash_amount"),
        qrisAmount: optMoney(item, "qris_amount"),
        transferAmount: optMoney(item, "transfer_amount"),
      };
    }),
    total: reqCount(record, "total"),
    limit: reqCount(record, "limit"),
    offset: reqCount(record, "offset"),
  };
}
