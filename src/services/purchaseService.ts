import { supabase } from "../lib/supabase";
import { describeRpcError, unwrapRpcResult } from "../utils/supabaseErrors";

/**
 * Layanan pembelian & pembayaran supplier: membungkus RPC 6a dan 6b.
 * Kuantitas dari RPC dinormalkan menjadi string kanonis, uang BIGINT Rupiah
 * menjadi string bilangan bulat. Kunci idempotensi dibuat lewat
 * `newIdempotencyKey()` oleh pemanggil: dipakai ulang saat pengguna mencoba
 * lagi setelah galat, dibuat baru setelah sukses. Semua RPC di sini khusus
 * OWNER/ADMIN (tulis khusus ADMIN); kasir tidak memakai layanan ini.
 */
export class PurchaseServiceError extends Error {
  readonly code?: string;
  readonly details?: Record<string, unknown>;

  constructor(
    message: string,
    code?: string,
    details?: Record<string, unknown>,
  ) {
    super(message);
    this.name = "PurchaseServiceError";
    this.code = code;
    this.details = details;
  }
}

export function newIdempotencyKey(): string {
  return crypto.randomUUID();
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function invalid(field: string): never {
  throw new PurchaseServiceError(`Format ${field} dari server tidak valid.`);
}

function getResponseCode(response: unknown): string | undefined {
  if (!isRecord(response)) return undefined;
  if (typeof response.code === "string") return response.code;
  if (isRecord(response.error) && typeof response.error.code === "string") {
    return response.error.code;
  }
  return undefined;
}

function getResponseDetails(
  response: unknown,
): Record<string, unknown> | undefined {
  if (!isRecord(response) || !isRecord(response.error)) return undefined;
  const { code: _code, message: _message, ...details } = response.error;
  return details;
}

function unwrap<T>(
  response: unknown,
  error: { code?: string; message?: string } | null,
  fallback: string,
): T {
  if (error) {
    const mapped = describeRpcError(error as never);
    if (mapped) throw new PurchaseServiceError(mapped.message, error.code);
    throw new PurchaseServiceError(fallback, error.code);
  }
  const result = unwrapRpcResult<T>(response);
  if (result.ok) return result.data;
  throw new PurchaseServiceError(
    result.error.message,
    getResponseCode(response),
    getResponseDetails(response),
  );
}

function reqString(record: Record<string, unknown>, key: string): string {
  const value = record[key];
  if (typeof value !== "string") invalid(key);
  return value as string;
}

function optString(
  record: Record<string, unknown>,
  key: string,
): string | null {
  const value = record[key];
  if (value === null || value === undefined) return null;
  if (typeof value !== "string") invalid(key);
  return value as string;
}

function quantityText(value: unknown, field: string): string {
  if (typeof value !== "number" && typeof value !== "string") invalid(field);
  if (typeof value === "number" && !Number.isFinite(value)) invalid(field);
  const raw = String(value).trim();
  if (!/^-?\d+(?:\.\d+)?$/.test(raw)) invalid(field);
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

function moneyText(value: unknown, field: string): string | null {
  if (value === null || value === undefined) return null;
  if (typeof value === "number") {
    if (!Number.isSafeInteger(value)) invalid(field);
    return String(value);
  }
  if (typeof value !== "string" || !/^-?\d+$/.test(value.trim())) {
    invalid(field);
  }
  return value.trim().replace(/^-?0+(?=\d)/, (m) => (m.startsWith("-") ? "-" : ""));
}

function reqMoney(record: Record<string, unknown>, key: string): string {
  const value = moneyText(record[key], key);
  if (value === null) invalid(key);
  return value as string;
}

function reqCount(record: Record<string, unknown>, key: string): number {
  const value = record[key];
  if (typeof value === "number" && Number.isSafeInteger(value) && value >= 0) {
    return value;
  }
  if (typeof value === "string" && /^\d+$/.test(value.trim())) {
    const parsed = Number(value.trim());
    if (Number.isSafeInteger(parsed)) return parsed;
  }
  return invalid(key);
}

function parsePurchaseReturnStatus(
  record: Record<string, unknown>,
): "NONE" | "PARTIAL" | "FULL" {
  const value = reqString(record, "return_status");
  if (value === "NONE" || value === "PARTIAL" || value === "FULL") {
    return value;
  }
  return invalid("return_status");
}

function reqArray(record: Record<string, unknown>, key: string): unknown[] {
  const value = record[key];
  if (!Array.isArray(value)) invalid(key);
  return value;
}

function asRecord(value: unknown, field: string): Record<string, unknown> {
  if (!isRecord(value)) invalid(field);
  return value as Record<string, unknown>;
}

const PAGE_DEFAULT = 50;

// ---------------------------------------------------------------------------
// 6a — Pembelian: preview, create, list, get
// ---------------------------------------------------------------------------

export interface PurchaseItemInput {
  productId: string;
  unitId: string;
  quantity: string | number;
  unitPrice: string | number;
  expiresAt?: string | null;
}

export interface PurchasePreviewItem {
  index: number;
  productId: string;
  productName: string;
  sku: string;
  unitId: string;
  unitCode: string;
  unitName: string;
  quantity: string;
  factorToBase: string;
  baseQuantity: string;
  unitPrice: string;
  lineTotal: string;
  discountAllocated: string;
  lineNet: string;
  unitCost: string;
  roundingDiff: string;
  expiresAt: string | null;
  currentReferenceCost: string | null;
  costChangePercent: string | null;
}

export interface PurchasePreview {
  items: PurchasePreviewItem[];
  subtotal: string;
  discount: string;
  total: string;
}

export async function previewPurchase(input: {
  items: PurchaseItemInput[];
  discount?: string | number;
}): Promise<PurchasePreview> {
  const { data, error } = await supabase.rpc("purchase_preview", {
    p_items: input.items.map((item) => ({
      product_id: item.productId,
      unit_id: item.unitId,
      quantity: String(item.quantity),
      unit_price: String(item.unitPrice),
      ...(item.expiresAt ? { expires_at: item.expiresAt } : {}),
    })),
    p_discount: String(input.discount ?? 0),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal membuat pratinjau pembelian."),
    "pratinjau pembelian",
  );
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item pratinjau pembelian");
      return {
        index: reqCount(item, "index"),
        productId: reqString(item, "product_id"),
        productName: reqString(item, "product_name"),
        sku: reqString(item, "sku"),
        unitId: reqString(item, "unit_id"),
        unitCode: reqString(item, "unit_code"),
        unitName: reqString(item, "unit_name"),
        quantity: reqQuantity(item, "quantity"),
        factorToBase: quantityText(item.factor_to_base, "factor_to_base"),
        baseQuantity: reqQuantity(item, "base_quantity"),
        unitPrice: reqMoney(item, "unit_price"),
        lineTotal: reqMoney(item, "line_total"),
        discountAllocated: reqMoney(item, "discount_allocated"),
        lineNet: reqMoney(item, "line_net"),
        unitCost: reqMoney(item, "unit_cost"),
        roundingDiff: reqMoney(item, "rounding_diff"),
        expiresAt: optString(item, "expires_at"),
        currentReferenceCost: moneyText(item.current_reference_cost, "current_reference_cost"),
        costChangePercent:
          item.cost_change_percent === null || item.cost_change_percent === undefined
            ? null
            : quantityText(item.cost_change_percent, "cost_change_percent"),
      };
    }),
    subtotal: reqMoney(record, "subtotal"),
    discount: reqMoney(record, "discount"),
    total: reqMoney(record, "total"),
  };
}

export type PurchasePaymentMethod = "CASH" | "TRANSFER";

export interface PurchaseCreateItemResult {
  productId: string;
  productName: string;
  sku: string;
  unitId: string;
  unitCode: string;
  quantity: string;
  factorToBase: string;
  baseQuantity: string;
  unitPrice: string;
  lineTotal: string;
  discountAllocated: string;
  lineNet: string;
  unitCost: string;
  roundingDiff: string;
  batchId: string;
  batchCode: string;
  expiresAt: string | null;
}

export interface PurchaseCreateResult {
  purchaseId: string;
  docNumber: string;
  purchaseDate: string;
  supplierId: string | null;
  supplierName: string | null;
  supplierInvoice: string | null;
  locationCode: string;
  locationId: string;
  subtotal: string;
  discount: string;
  total: string;
  paidTotal: string;
  remaining: string;
  paymentStatus: string;
  note: string | null;
  items: PurchaseCreateItemResult[];
  idempotencyKey: string | null;
}

export async function createPurchase(input: {
  supplierId?: string | null;
  supplierName?: string | null;
  supplierInvoice?: string | null;
  location: "WAREHOUSE" | "STORE";
  purchaseDate?: string | null;
  items: PurchaseItemInput[];
  discount?: string | number;
  paidAmount?: string | number;
  paymentMethod?: PurchasePaymentMethod | null;
  note?: string | null;
  idempotencyKey?: string;
}): Promise<PurchaseCreateResult> {
  const { data, error } = await supabase.rpc("purchase_create", {
    p_supplier_id: input.supplierId ?? null,
    p_supplier_name: input.supplierName?.trim() || null,
    p_supplier_invoice: input.supplierInvoice?.trim() || null,
    p_location: input.location,
    p_purchase_date: input.purchaseDate || null,
    p_items: input.items.map((item) => ({
      product_id: item.productId,
      unit_id: item.unitId,
      quantity: String(item.quantity),
      unit_price: String(item.unitPrice),
      ...(item.expiresAt ? { expires_at: item.expiresAt } : {}),
    })),
    p_discount: String(input.discount ?? 0),
    p_paid_amount: String(input.paidAmount ?? 0),
    p_payment_method: input.paymentMethod ?? null,
    p_note: input.note?.trim() || null,
    p_idempotency_key: input.idempotencyKey ?? newIdempotencyKey(),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal mencatat pembelian."),
    "hasil pembelian",
  );
  return {
    purchaseId: reqString(record, "purchase_id"),
    docNumber: reqString(record, "doc_number"),
    purchaseDate: reqString(record, "purchase_date"),
    supplierId: optString(record, "supplier_id"),
    supplierName: optString(record, "supplier_name"),
    supplierInvoice: optString(record, "supplier_invoice"),
    locationCode: reqString(record, "location_code"),
    locationId: reqString(record, "location_id"),
    subtotal: reqMoney(record, "subtotal"),
    discount: reqMoney(record, "discount"),
    total: reqMoney(record, "total"),
    paidTotal: reqMoney(record, "paid_total"),
    remaining: reqMoney(record, "remaining"),
    paymentStatus: reqString(record, "payment_status"),
    note: optString(record, "note"),
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item pembelian");
      return {
        productId: reqString(item, "product_id"),
        productName: reqString(item, "product_name"),
        sku: reqString(item, "sku"),
        unitId: reqString(item, "unit_id"),
        unitCode: reqString(item, "unit_code"),
        quantity: reqQuantity(item, "quantity"),
        factorToBase: quantityText(item.factor_to_base, "factor_to_base"),
        baseQuantity: reqQuantity(item, "base_quantity"),
        unitPrice: reqMoney(item, "unit_price"),
        lineTotal: reqMoney(item, "line_total"),
        discountAllocated: reqMoney(item, "discount_allocated"),
        lineNet: reqMoney(item, "line_net"),
        unitCost: reqMoney(item, "unit_cost"),
        roundingDiff: reqMoney(item, "rounding_diff"),
        batchId: reqString(item, "batch_id"),
        batchCode: reqString(item, "batch_code"),
        expiresAt: optString(item, "expires_at"),
      };
    }),
    idempotencyKey: optString(record, "idempotency_key"),
  };
}

export type PurchasePaymentStatusFilter = "ALL" | "UNPAID" | "PARTIAL" | "PAID";

export interface PurchaseListItem {
  purchaseId: string;
  docNumber: string;
  purchaseDate: string;
  supplierId: string | null;
  supplierName: string | null;
  supplierIsTemporary: boolean;
  supplierInvoice: string | null;
  locationCode: string;
  locationName: string;
  locationId: string;
  subtotal: string;
  discount: string;
  total: string;
  paidTotal: string;
  returnedTotal: string;
  remaining: string;
  paymentStatus: string;
  returnStatus: "NONE" | "PARTIAL" | "FULL";
  note: string | null;
  createdAt: string;
  createdBy: string;
  createdByName: string | null;
  itemCount: number;
}

export interface PurchaseListPage {
  items: PurchaseListItem[];
  total: number;
  counts: { all: number; unpaid: number; partial: number; paid: number };
  limit: number;
  offset: number;
}

export async function listPurchases(input?: {
  search?: string;
  supplierId?: string | null;
  paymentStatus?: PurchasePaymentStatusFilter;
  dateFrom?: string | null;
  dateTo?: string | null;
  limit?: number;
  offset?: number;
}): Promise<PurchaseListPage> {
  const { data, error } = await supabase.rpc("purchase_list", {
    p_search: input?.search?.trim() || null,
    p_supplier_id: input?.supplierId ?? null,
    p_payment_status: input?.paymentStatus ?? "ALL",
    p_date_from: input?.dateFrom || null,
    p_date_to: input?.dateTo || null,
    p_limit: input?.limit ?? PAGE_DEFAULT,
    p_offset: input?.offset ?? 0,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat daftar pembelian."),
    "daftar pembelian",
  );
  const counts = asRecord(record.counts, "counts pembelian");
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item daftar pembelian");
      const temporary = item.supplier_is_temporary;
      if (typeof temporary !== "boolean") invalid("supplier_is_temporary");
      return {
        purchaseId: reqString(item, "purchase_id"),
        docNumber: reqString(item, "doc_number"),
        purchaseDate: reqString(item, "purchase_date"),
        supplierId: optString(item, "supplier_id"),
        supplierName: optString(item, "supplier_name"),
        supplierIsTemporary: temporary as boolean,
        supplierInvoice: optString(item, "supplier_invoice"),
        locationCode: reqString(item, "location_code"),
        locationName: reqString(item, "location_name"),
        locationId: reqString(item, "location_id"),
        subtotal: reqMoney(item, "subtotal"),
        discount: reqMoney(item, "discount"),
        total: reqMoney(item, "total"),
        paidTotal: reqMoney(item, "paid_total"),
        returnedTotal: reqMoney(item, "returned_total"),
        remaining: reqMoney(item, "remaining"),
        paymentStatus: reqString(item, "payment_status"),
        returnStatus: parsePurchaseReturnStatus(item),
        note: optString(item, "note"),
        createdAt: reqString(item, "created_at"),
        createdBy: reqString(item, "created_by"),
        createdByName: optString(item, "created_by_name"),
        itemCount: reqCount(item, "item_count"),
      };
    }),
    total: reqCount(record, "total"),
    counts: {
      all: reqCount(counts, "all"),
      unpaid: reqCount(counts, "unpaid"),
      partial: reqCount(counts, "partial"),
      paid: reqCount(counts, "paid"),
    },
    limit: reqCount(record, "limit"),
    offset: reqCount(record, "offset"),
  };
}

export interface PurchaseDetailItem {
  purchaseItemId: string;
  productId: string;
  productName: string;
  sku: string;
  unitId: string;
  unitCode: string;
  unitName: string;
  quantity: string;
  unitPrice: string;
  factorToBase: string;
  baseQuantity: string;
  lineTotal: string;
  discountAllocated: string;
  lineNet: string;
  unitCost: string;
  roundingDiff: string;
  expiresAt: string | null;
  batchId: string;
  batchCode: string;
  batchStatus: string;
}

export interface PurchasePayment {
  paymentId: string;
  amount: string;
  method: string;
  paidAt: string;
  note: string | null;
  createdBy: string | null;
  createdByName: string | null;
}

export interface PurchaseDetail {
  purchaseId: string;
  docNumber: string;
  purchaseDate: string;
  supplierId: string | null;
  supplierName: string | null;
  supplierIsTemporary: boolean;
  supplierInvoice: string | null;
  locationId: string;
  locationCode: string;
  locationName: string;
  subtotal: string;
  discount: string;
  total: string;
  paidTotal: string;
  returnedTotal: string;
  remaining: string;
  paymentStatus: string;
  returnStatus: "NONE" | "PARTIAL" | "FULL";
  note: string | null;
  createdAt: string;
  createdBy: string;
  createdByName: string | null;
  itemCount: number;
  items: PurchaseDetailItem[];
  payments: PurchasePayment[];
}

export async function getPurchase(
  purchaseId: string,
): Promise<PurchaseDetail> {
  const { data, error } = await supabase.rpc("purchase_get", {
    p_purchase_id: purchaseId,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat detail pembelian."),
    "detail pembelian",
  );
  const temporary = record.supplier_is_temporary;
  if (typeof temporary !== "boolean") invalid("supplier_is_temporary");
  return {
    purchaseId: reqString(record, "purchase_id"),
    docNumber: reqString(record, "doc_number"),
    purchaseDate: reqString(record, "purchase_date"),
    supplierId: optString(record, "supplier_id"),
    supplierName: optString(record, "supplier_name"),
    supplierIsTemporary: temporary as boolean,
    supplierInvoice: optString(record, "supplier_invoice"),
    locationId: reqString(record, "location_id"),
    locationCode: reqString(record, "location_code"),
    locationName: reqString(record, "location_name"),
    subtotal: reqMoney(record, "subtotal"),
    discount: reqMoney(record, "discount"),
    total: reqMoney(record, "total"),
    paidTotal: reqMoney(record, "paid_total"),
    returnedTotal: reqMoney(record, "returned_total"),
    remaining: reqMoney(record, "remaining"),
    paymentStatus: reqString(record, "payment_status"),
    returnStatus: parsePurchaseReturnStatus(record),
    note: optString(record, "note"),
    createdAt: reqString(record, "created_at"),
    createdBy: reqString(record, "created_by"),
    createdByName: optString(record, "created_by_name"),
    itemCount: reqCount(record, "item_count"),
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item detail pembelian");
      return {
        purchaseItemId: reqString(item, "purchase_item_id"),
        productId: reqString(item, "product_id"),
        productName: reqString(item, "product_name"),
        sku: reqString(item, "sku"),
        unitId: reqString(item, "unit_id"),
        unitCode: reqString(item, "unit_code"),
        unitName: reqString(item, "unit_name"),
        quantity: reqQuantity(item, "quantity"),
        unitPrice: reqMoney(item, "unit_price"),
        factorToBase: quantityText(item.factor_to_base, "factor_to_base"),
        baseQuantity: reqQuantity(item, "base_quantity"),
        lineTotal: reqMoney(item, "line_total"),
        discountAllocated: reqMoney(item, "discount_allocated"),
        lineNet: reqMoney(item, "line_net"),
        unitCost: reqMoney(item, "unit_cost"),
        roundingDiff: reqMoney(item, "rounding_diff"),
        expiresAt: optString(item, "expires_at"),
        batchId: reqString(item, "batch_id"),
        batchCode: reqString(item, "batch_code"),
        batchStatus: reqString(item, "batch_status"),
      };
    }),
    payments: reqArray(record, "payments").map((value) => {
      const payment = asRecord(value, "pembayaran pembelian");
      return {
        paymentId: reqString(payment, "payment_id"),
        amount: reqMoney(payment, "amount"),
        method: reqString(payment, "method"),
        paidAt: reqString(payment, "paid_at"),
        note: optString(payment, "note"),
        createdBy: optString(payment, "created_by"),
        createdByName: optString(payment, "created_by_name"),
      };
    }),
  };
}

// ---------------------------------------------------------------------------
// 6b — Pembayaran utang supplier (dibungkus sekarang, dipakai UI di 6c-2)
// ---------------------------------------------------------------------------

export interface SupplierPaymentRecordResult {
  paymentId: string;
  purchaseId: string;
  docNumber: string;
  amount: string;
  method: string;
  paidAt: string;
  note: string | null;
  paidTotal: string;
  remaining: string;
  paymentStatus: string;
  idempotencyKey: string | null;
}

export async function recordSupplierPayment(input: {
  purchaseId: string;
  amount: string | number;
  method: PurchasePaymentMethod;
  note?: string | null;
  idempotencyKey?: string;
}): Promise<SupplierPaymentRecordResult> {
  const { data, error } = await supabase.rpc("supplier_payment_record", {
    p_purchase_id: input.purchaseId,
    p_amount: String(input.amount),
    p_method: input.method,
    p_note: input.note?.trim() || null,
    p_idempotency_key: input.idempotencyKey ?? newIdempotencyKey(),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal mencatat pembayaran supplier."),
    "hasil pembayaran supplier",
  );
  return {
    paymentId: reqString(record, "payment_id"),
    purchaseId: reqString(record, "purchase_id"),
    docNumber: reqString(record, "doc_number"),
    amount: reqMoney(record, "amount"),
    method: reqString(record, "method"),
    paidAt: reqString(record, "paid_at"),
    note: optString(record, "note"),
    paidTotal: reqMoney(record, "paid_total"),
    remaining: reqMoney(record, "remaining"),
    paymentStatus: reqString(record, "payment_status"),
    idempotencyKey: optString(record, "idempotency_key"),
  };
}

export interface SupplierPaymentAllocation {
  paymentId: string;
  purchaseId: string;
  docNumber: string;
  purchaseDate: string;
  amount: string;
  paidTotal: string;
  remaining: string;
  paymentStatus: string;
}

export interface SupplierPaymentAllocateResult {
  paymentGroupId: string;
  supplierId: string;
  amount: string;
  method: string;
  note: string | null;
  allocations: SupplierPaymentAllocation[];
  purchaseCount: number;
  totalOutstandingBefore: string;
  remainingTotalAfter: string;
  idempotencyKey: string | null;
}

export async function allocateSupplierPayment(input: {
  supplierId: string;
  amount: string | number;
  method: PurchasePaymentMethod;
  note?: string | null;
  idempotencyKey?: string;
}): Promise<SupplierPaymentAllocateResult> {
  const { data, error } = await supabase.rpc("supplier_payment_allocate", {
    p_supplier_id: input.supplierId,
    p_amount: String(input.amount),
    p_method: input.method,
    p_note: input.note?.trim() || null,
    p_idempotency_key: input.idempotencyKey ?? newIdempotencyKey(),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal mengalokasikan pembayaran supplier."),
    "hasil alokasi pembayaran",
  );
  return {
    paymentGroupId: reqString(record, "payment_group_id"),
    supplierId: reqString(record, "supplier_id"),
    amount: reqMoney(record, "amount"),
    method: reqString(record, "method"),
    note: optString(record, "note"),
    allocations: reqArray(record, "allocations").map((value) => {
      const alloc = asRecord(value, "alokasi pembayaran");
      return {
        paymentId: reqString(alloc, "payment_id"),
        purchaseId: reqString(alloc, "purchase_id"),
        docNumber: reqString(alloc, "doc_number"),
        purchaseDate: reqString(alloc, "purchase_date"),
        amount: reqMoney(alloc, "amount"),
        paidTotal: reqMoney(alloc, "paid_total"),
        remaining: reqMoney(alloc, "remaining"),
        paymentStatus: reqString(alloc, "payment_status"),
      };
    }),
    purchaseCount: reqCount(record, "purchase_count"),
    totalOutstandingBefore: reqMoney(record, "total_outstanding_before"),
    remainingTotalAfter: reqMoney(record, "remaining_total_after"),
    idempotencyKey: optString(record, "idempotency_key"),
  };
}

export type SupplierPayableSummaryStatus = "OPEN" | "ALL";

export interface SupplierPayableSummaryItem {
  supplierId: string;
  supplierName: string;
  openPurchaseCount: number;
  purchaseCount: number;
  totalPurchaseAmount: string;
  totalPaid: string;
  totalOutstanding: string;
  oldestOpenDate: string | null;
}

export interface SupplierPayableSummaryPage {
  items: SupplierPayableSummaryItem[];
  total: number;
  totals: { totalOutstanding: string; openPurchaseCount: number };
  limit: number;
  offset: number;
}

export async function listSupplierPayableSummary(input?: {
  search?: string;
  status?: SupplierPayableSummaryStatus;
  limit?: number;
  offset?: number;
}): Promise<SupplierPayableSummaryPage> {
  const { data, error } = await supabase.rpc("supplier_payable_summary_list", {
    p_search: input?.search?.trim() || null,
    p_status: input?.status ?? "OPEN",
    p_limit: input?.limit ?? PAGE_DEFAULT,
    p_offset: input?.offset ?? 0,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat ringkasan utang supplier."),
    "ringkasan utang supplier",
  );
  const totals = asRecord(record.totals, "totals utang supplier");
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item ringkasan utang");
      return {
        supplierId: reqString(item, "supplier_id"),
        supplierName: reqString(item, "supplier_name"),
        openPurchaseCount: reqCount(item, "open_purchase_count"),
        purchaseCount: reqCount(item, "purchase_count"),
        totalPurchaseAmount: reqMoney(item, "total_purchase_amount"),
        totalPaid: reqMoney(item, "total_paid"),
        totalOutstanding: reqMoney(item, "total_outstanding"),
        oldestOpenDate: optString(item, "oldest_open_date"),
      };
    }),
    total: reqCount(record, "total"),
    totals: {
      totalOutstanding: reqMoney(totals, "total_outstanding"),
      openPurchaseCount: reqCount(totals, "open_purchase_count"),
    },
    limit: reqCount(record, "limit"),
    offset: reqCount(record, "offset"),
  };
}

export interface SupplierPayableItem {
  purchaseId: string;
  docNumber: string;
  purchaseDate: string;
  supplierInvoice: string | null;
  total: string;
  paidTotal: string;
  remaining: string;
  paymentStatus: string;
}

export interface SupplierPayablePage {
  items: SupplierPayableItem[];
  total: number;
  summary: { totalOutstanding: string; openPurchaseCount: number };
  limit: number;
  offset: number;
}

export async function listSupplierPayables(input: {
  supplierId: string;
  limit?: number;
  offset?: number;
}): Promise<SupplierPayablePage> {
  const { data, error } = await supabase.rpc("supplier_payable_list", {
    p_supplier_id: input.supplierId,
    p_limit: input.limit ?? PAGE_DEFAULT,
    p_offset: input.offset ?? 0,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat daftar utang supplier."),
    "daftar utang supplier",
  );
  const summary = asRecord(record.summary, "ringkasan daftar utang");
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item daftar utang");
      return {
        purchaseId: reqString(item, "purchase_id"),
        docNumber: reqString(item, "doc_number"),
        purchaseDate: reqString(item, "purchase_date"),
        supplierInvoice: optString(item, "supplier_invoice"),
        total: reqMoney(item, "total"),
        paidTotal: reqMoney(item, "paid_total"),
        remaining: reqMoney(item, "remaining"),
        paymentStatus: reqString(item, "payment_status"),
      };
    }),
    total: reqCount(record, "total"),
    summary: {
      totalOutstanding: reqMoney(summary, "total_outstanding"),
      openPurchaseCount: reqCount(summary, "open_purchase_count"),
    },
    limit: reqCount(record, "limit"),
    offset: reqCount(record, "offset"),
  };
}

export interface SupplierPaymentListItem {
  paymentId: string;
  purchaseId: string;
  docNumber: string;
  supplierId: string | null;
  supplierName: string | null;
  supplierIsTemporary: boolean;
  amount: string;
  method: string;
  paidAt: string;
  note: string | null;
  createdBy: string | null;
  createdByName: string | null;
  paymentGroupId: string | null;
}

export interface SupplierPaymentListPage {
  items: SupplierPaymentListItem[];
  total: number;
  limit: number;
  offset: number;
}

export async function listSupplierPayments(input?: {
  supplierId?: string | null;
  purchaseId?: string | null;
  limit?: number;
  offset?: number;
}): Promise<SupplierPaymentListPage> {
  const { data, error } = await supabase.rpc("supplier_payment_list", {
    p_supplier_id: input?.supplierId ?? null,
    p_purchase_id: input?.purchaseId ?? null,
    p_limit: input?.limit ?? PAGE_DEFAULT,
    p_offset: input?.offset ?? 0,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat riwayat pembayaran supplier."),
    "riwayat pembayaran supplier",
  );
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item riwayat pembayaran");
      const temporary = item.supplier_is_temporary;
      if (typeof temporary !== "boolean") invalid("supplier_is_temporary");
      return {
        paymentId: reqString(item, "payment_id"),
        purchaseId: reqString(item, "purchase_id"),
        docNumber: reqString(item, "doc_number"),
        supplierId: optString(item, "supplier_id"),
        supplierName: optString(item, "supplier_name"),
        supplierIsTemporary: temporary as boolean,
        amount: reqMoney(item, "amount"),
        method: reqString(item, "method"),
        paidAt: reqString(item, "paid_at"),
        note: optString(item, "note"),
        createdBy: optString(item, "created_by"),
        createdByName: optString(item, "created_by_name"),
        paymentGroupId: optString(item, "payment_group_id"),
      };
    }),
    total: reqCount(record, "total"),
    limit: reqCount(record, "limit"),
    offset: reqCount(record, "offset"),
  };
}
