import { supabase } from "../lib/supabase";
import {
  asRecord,
  optString,
  parseRpcResponse,
  RpcFormatError,
  reqArray,
  reqCount,
  reqMoney,
  reqString,
  type ParsedRpc,
} from "./rpcService";
import { getPurchase } from "./purchaseService";

/**
 * Layanan retur ke supplier (Tahap 8c-2): data yang dapat diretur,
 * pratinjau, simpan retur, daftar/detail retur. Nama RPC, parameter, dan
 * kunci hasil mengikuti migration `20261226100000_supplier_returns.sql`.
 *
 * Nominal BIGINT Rupiah dinormalkan ke string bilangan bulat; kuantitas
 * ke string desimal kanonik (maksimal 3 angka desimal). Semua RPC khusus
 * OWNER/ADMIN; kasir -> AUTH2. Tidak ada persetujuan PIN untuk retur
 * supplier.
 */
export class PurchaseReturnServiceError extends Error {
  readonly code?: string;
  readonly details?: Record<string, unknown>;

  constructor(
    message: string,
    code?: string,
    details?: Record<string, unknown>,
  ) {
    super(message);
    this.name = "PurchaseReturnServiceError";
    this.code = code;
    this.details = details;
  }
}

const CODE_MESSAGES: Record<string, string> = {
  PRT01: "Pembelian atau baris pembelian tidak valid.",
  PRT02: "Kuantitas retur melebihi sisa yang dapat diretur.",
  PRT03: "Stok batch tidak mencukupi untuk kuantitas retur.",
  PRT04: "Alasan, kuantitas, atau input tidak valid.",
  AUTH2: "Anda tidak memiliki izin untuk tindakan ini.",
  IDE01:
    "Kunci idempotensi sudah dipakai untuk permintaan berbeda. Muat ulang halaman lalu coba lagi.",
  MD02: "Data yang dikirim belum lengkap atau tidak valid.",
  MD03: "Data tidak ditemukan.",
};

/**
 * Petakan kode galat RPC ke pesan Indonesia yang sama dengan mockup.
 * Detail `available` (PRT03) dan `quantity_requested`/`quantity_returnable`
 * (PRT02) disisipkan ke pesan bila tersedia.
 */
export function describePurchaseReturnError(
  code: string | undefined,
  rawMessage: string,
  details?: Record<string, unknown>,
): string | null {
  if (code === "PRT03") {
    const available = details?.available;
    const base =
      rawMessage || "Stok batch tidak mencukupi untuk kuantitas retur.";
    if (available != null) {
      return `${base} Tersedia ${available}.`;
    }
    return base;
  }
  if (code === "PRT02") {
    const requested = details?.quantity_requested;
    const returnable = details?.quantity_returnable;
    const base =
      rawMessage || "Kuantitas retur melebihi sisa yang dapat diretur.";
    if (requested != null && returnable != null) {
      return `${base} Diminta ${requested}, sisa bisa diretur ${returnable}.`;
    }
    return base;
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
    throw new PurchaseReturnServiceError(
      describePurchaseReturnError(parsed.code, parsed.message, parsed.details) ??
        parsed.message ??
        fallback,
      parsed.code,
      parsed.details,
    );
  }
  return parsed.data;
}

function invalid(field: string): never {
  throw new RpcFormatError(field);
}

/** Kuantitas desimal kanonik: maksimal 3 angka desimal, tidak ada nol leading. */
function canonicalQuantity(value: unknown, field: string): string {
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

/** Tambah dua bilangan desimal teks (a + b), hasil kanonik. */
function addDecimalText(a: string, b: string): string {
  const scale = 6;
  const scaleNum = (text: string): bigint => {
    const [whole, fraction = ""] = text.split(".");
    const padded = (fraction + "0".repeat(scale)).slice(0, scale);
    return BigInt(whole || "0") * 10n ** BigInt(scale) + BigInt(padded);
  };
  const sum = scaleNum(a) + scaleNum(b);
  const intPart = (sum / 10n ** BigInt(scale)).toString();
  const fracPart = (sum % 10n ** BigInt(scale))
    .toString()
    .padStart(scale, "0")
    .replace(/0+$/, "");
  return `${intPart}${fracPart ? `.${fracPart}` : ""}`;
}

/** Kurang dua bilangan desimal teks (a - b), hasil kanonik. */
function subtractDecimalText(a: string, b: string): string {
  const scale = 6;
  const scaleNum = (text: string): bigint => {
    const [whole, fraction = ""] = text.split(".");
    const padded = (fraction + "0".repeat(scale)).slice(0, scale);
    return BigInt(whole || "0") * 10n ** BigInt(scale) + BigInt(padded);
  };
  const diff = scaleNum(a) - scaleNum(b);
  const negative = diff < 0n;
  const abs = negative ? -diff : diff;
  const intPart = (abs / 10n ** BigInt(scale)).toString();
  const fracPart = (abs % 10n ** BigInt(scale))
    .toString()
    .padStart(scale, "0")
    .replace(/0+$/, "");
  const sign = negative ? "-" : "";
  return `${sign}${intPart}${fracPart ? `.${fracPart}` : ""}`;
}

/** Tambah dua uang teks (a + b), hasil bilangan bulat. */
function addMoneyText(a: string, b: string): string {
  return (BigInt(a) + BigInt(b)).toString();
}

// ---------------------------------------------------------------------------
// Returnable (klien: susun dari purchase_get + purchase_return_list/get)
// ---------------------------------------------------------------------------

export interface PurchaseReturnableItem {
  purchaseItemId: string;
  productId: string;
  productName: string;
  sku: string;
  unitId: string;
  unitCode: string;
  unitName: string;
  /** Kuantitas yang dibeli (satuan transaksi). */
  quantityBeli: string;
  /** Kuantitas yang sudah diretur (satuan transaksi). */
  quantityReturned: string;
  /** Kuantitas yang masih bisa diretur (satuan transaksi). */
  quantityReturnable: string;
  baseQuantity: string;
  unitPrice: string;
  batchId: string;
  batchCode: string;
}

export interface PurchaseReturnableResult {
  purchaseId: string;
  docNumber: string;
  supplierName: string;
  items: PurchaseReturnableItem[];
}

export async function purchaseReturnableGet(
  purchaseId: string,
): Promise<PurchaseReturnableResult> {
  const detail = await getPurchase(purchaseId);

  // Kumpulkan jumlah yang sudah diretur per purchase_item_id dari semua retur
  // pembelian ini. purchase_return_list tidak menyertakan item, jadi ambil
  // detail setiap retur melalui purchase_return_get.
  const returnedByItem = new Map<
    string,
    { quantity: string; value: string }
  >();
  const returnsPage = await purchaseReturnList({ purchaseId });
  for (const ret of returnsPage.items) {
    const retDetail = await purchaseReturnGet(ret.returnId);
    for (const item of retDetail.items) {
      const existing =
        returnedByItem.get(item.purchaseItemId) ??
        ({ quantity: "0", value: "0" } as {
          quantity: string;
          value: string;
        });
      returnedByItem.set(item.purchaseItemId, {
        quantity: addDecimalText(existing.quantity, item.quantity),
        value: addMoneyText(existing.value, item.value),
      });
    }
  }

  const items: PurchaseReturnableItem[] = detail.items.map((item) => {
    const returned = returnedByItem.get(item.purchaseItemId) ?? {
      quantity: "0",
      value: "0",
    };
    const quantityReturnable = subtractDecimalText(
      item.quantity,
      returned.quantity,
    );
    return {
      purchaseItemId: item.purchaseItemId,
      productId: item.productId,
      productName: item.productName,
      sku: item.sku,
      unitId: item.unitId,
      unitCode: item.unitCode,
      unitName: item.unitName,
      quantityBeli: item.quantity,
      quantityReturned: returned.quantity,
      quantityReturnable: quantityReturnable,
      baseQuantity: item.baseQuantity,
      unitPrice: item.unitPrice,
      batchId: item.batchId,
      batchCode: item.batchCode,
    };
  });

  return {
    purchaseId: detail.purchaseId,
    docNumber: detail.docNumber,
    supplierName: detail.supplierName ?? "",
    items,
  };
}

// ---------------------------------------------------------------------------
// Preview
// ---------------------------------------------------------------------------

export interface PurchaseReturnPreviewItem {
  purchaseItemId: string;
  productId: string;
  productName: string;
  sku: string;
  unitId: string;
  unitCode: string;
  unitName: string;
  quantityBeli: string;
  quantityReturnable: string;
  quantityRetur: string;
  baseQuantityRetur: string;
  valueRetur: string;
  lineNet: string;
  valueSisa: string;
  quantitySisa: string;
  stokTersedia: string;
  batchId: string;
  batchCode: string;
}

export interface PurchaseReturnPreviewResult {
  purchaseId: string;
  docNumber: string;
  totalValue: string;
  payableReduction: string;
  refundReceived: string;
  isFullReturn: boolean;
  sisaUtangSebelum: string;
  items: PurchaseReturnPreviewItem[];
}

export interface PurchaseReturnItemInput {
  purchaseItemId: string;
  quantity: string | number;
}

export async function purchaseReturnPreview(
  purchaseId: string,
  items: PurchaseReturnItemInput[],
): Promise<PurchaseReturnPreviewResult> {
  const { data, error } = await supabase.rpc("purchase_return_preview", {
    p_purchase_id: purchaseId,
    p_items: items.map((item) => ({
      purchase_item_id: item.purchaseItemId,
      quantity: canonicalQuantity(item.quantity, "quantity"),
    })),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal membuat pratinjau retur supplier."),
    "pratinjau retur supplier",
  );
  return {
    purchaseId: reqString(record, "purchase_id"),
    docNumber: reqString(record, "doc_number"),
    totalValue: reqMoney(record, "total_value"),
    payableReduction: reqMoney(record, "payable_reduction"),
    refundReceived: reqMoney(record, "refund_received"),
    isFullReturn: reqBoolean(record, "is_full_return"),
    sisaUtangSebelum: reqMoney(record, "sisa_utang_sebelum"),
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item pratinjau retur supplier");
      return {
        purchaseItemId: reqString(item, "purchase_item_id"),
        productId: reqString(item, "product_id"),
        productName: reqString(item, "product_name"),
        sku: reqString(item, "sku"),
        unitId: reqString(item, "unit_id"),
        unitCode: reqString(item, "unit_code"),
        unitName: reqString(item, "unit_name"),
        quantityBeli: reqQuantity(item, "quantity_beli"),
        quantityReturnable: reqQuantity(item, "quantity_returnable"),
        quantityRetur: reqQuantity(item, "quantity_retur"),
        baseQuantityRetur: reqQuantity(item, "base_quantity_retur"),
        valueRetur: reqMoney(item, "value_retur"),
        lineNet: reqMoney(item, "line_net"),
        valueSisa: reqMoney(item, "value_sisa"),
        quantitySisa: reqQuantity(item, "quantity_sisa"),
        stokTersedia: reqQuantity(item, "stok_tersedia"),
        batchId: reqString(item, "batch_id"),
        batchCode: reqString(item, "batch_code"),
      };
    }),
  };
}

function reqBoolean(
  record: Record<string, unknown>,
  key: string,
): boolean {
  const value = record[key];
  if (typeof value !== "boolean") invalid(key);
  return value;
}

function reqQuantity(
  record: Record<string, unknown>,
  key: string,
): string {
  return canonicalQuantity(record[key], key);
}

// ---------------------------------------------------------------------------
// Create
// ---------------------------------------------------------------------------

export interface PurchaseReturnCreateResult {
  returnId: string;
  returnNumber: string;
  purchaseId: string;
  docNumber: string;
  returnedAt: string;
  returnedBy: string;
  reason: string;
  totalValue: string;
  payableReduction: string;
  refundReceived: string;
  isFullReturn: boolean;
  idempotencyKey: string | null;
}

export async function purchaseReturnCreate(input: {
  purchaseId: string;
  items: PurchaseReturnItemInput[];
  reason: string;
  idempotencyKey: string;
}): Promise<PurchaseReturnCreateResult> {
  const { data, error } = await supabase.rpc("purchase_return_create", {
    p_purchase_id: input.purchaseId,
    p_items: input.items.map((item) => ({
      purchase_item_id: item.purchaseItemId,
      quantity: canonicalQuantity(item.quantity, "quantity"),
    })),
    p_reason: input.reason,
    p_idempotency_key: input.idempotencyKey,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal mencatat retur supplier."),
    "hasil retur supplier",
  );
  return {
    returnId: reqString(record, "return_id"),
    returnNumber: reqString(record, "return_number"),
    purchaseId: reqString(record, "purchase_id"),
    docNumber: reqString(record, "doc_number"),
    returnedAt: reqString(record, "returned_at"),
    returnedBy: reqString(record, "returned_by"),
    reason: reqString(record, "reason"),
    totalValue: reqMoney(record, "total_value"),
    payableReduction: reqMoney(record, "payable_reduction"),
    refundReceived: reqMoney(record, "refund_received"),
    isFullReturn: reqBoolean(record, "is_full_return"),
    idempotencyKey: optString(record, "idempotency_key"),
  };
}

// ---------------------------------------------------------------------------
// Get
// ---------------------------------------------------------------------------

export interface PurchaseReturnItem {
  purchaseReturnItemId: string;
  purchaseItemId: string;
  productId: string;
  batchId: string;
  quantity: string;
  baseQuantity: string;
  value: string;
}

export interface PurchaseReturnAllocation {
  purchaseReturnAllocationId: string;
  purchaseReturnItemId: string;
  locationId: string;
  quantity: string;
  stockMovementId: string | null;
}

export interface PurchaseReturnDetail {
  returnId: string;
  returnNumber: string;
  purchaseId: string;
  docNumber: string;
  returnedAt: string;
  returnedBy: string;
  reason: string;
  totalValue: string;
  payableReduction: string;
  refundReceived: string;
  isFullReturn: boolean;
  items: PurchaseReturnItem[];
  allocations: PurchaseReturnAllocation[];
}

export async function purchaseReturnGet(
  returnId: string,
): Promise<PurchaseReturnDetail> {
  const { data, error } = await supabase.rpc("purchase_return_get", {
    p_return_id: returnId,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat detail retur supplier."),
    "detail retur supplier",
  );
  return {
    returnId: reqString(record, "return_id"),
    returnNumber: reqString(record, "return_number"),
    purchaseId: reqString(record, "purchase_id"),
    docNumber: reqString(record, "doc_number"),
    returnedAt: reqString(record, "returned_at"),
    returnedBy: reqString(record, "returned_by"),
    reason: reqString(record, "reason"),
    totalValue: reqMoney(record, "total_value"),
    payableReduction: reqMoney(record, "payable_reduction"),
    refundReceived: reqMoney(record, "refund_received"),
    isFullReturn: reqBoolean(record, "is_full_return"),
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item detail retur supplier");
      return {
        purchaseReturnItemId: reqString(item, "purchase_return_item_id"),
        purchaseItemId: reqString(item, "purchase_item_id"),
        productId: reqString(item, "product_id"),
        batchId: reqString(item, "batch_id"),
        quantity: reqQuantity(item, "quantity"),
        baseQuantity: reqQuantity(item, "base_quantity"),
        value: reqMoney(item, "value"),
      };
    }),
    allocations: reqArray(record, "allocations").map((value) => {
      const alloc = asRecord(value, "alokasi detail retur supplier");
      return {
        purchaseReturnAllocationId: reqString(
          alloc,
          "purchase_return_allocation_id",
        ),
        purchaseReturnItemId: reqString(alloc, "purchase_return_item_id"),
        locationId: reqString(alloc, "location_id"),
        quantity: reqQuantity(alloc, "quantity"),
        stockMovementId: optString(alloc, "stock_movement_id"),
      };
    }),
  };
}

// ---------------------------------------------------------------------------
// List
// ---------------------------------------------------------------------------

export interface PurchaseReturnListItem {
  returnId: string;
  returnNumber: string;
  purchaseId: string;
  docNumber: string;
  returnedAt: string;
  returnedBy: string;
  reason: string;
  totalValue: string;
  payableReduction: string;
  refundReceived: string;
}

export interface PurchaseReturnListPage {
  items: PurchaseReturnListItem[];
  total: number;
  limit: number;
  offset: number;
}

export async function purchaseReturnList(input?: {
  purchaseId?: string | null;
  dateFrom?: string | null;
  dateTo?: string | null;
  limit?: number;
  offset?: number;
}): Promise<PurchaseReturnListPage> {
  const { data, error } = await supabase.rpc("purchase_return_list", {
    p_purchase_id: input?.purchaseId ?? null,
    p_from: input?.dateFrom || null,
    p_to: input?.dateTo || null,
    p_limit: input?.limit ?? 50,
    p_offset: input?.offset ?? 0,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat daftar retur supplier."),
    "daftar retur supplier",
  );
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item daftar retur supplier");
      return {
        returnId: reqString(item, "return_id"),
        returnNumber: reqString(item, "return_number"),
        purchaseId: reqString(item, "purchase_id"),
        docNumber: reqString(item, "doc_number"),
        returnedAt: reqString(item, "returned_at"),
        returnedBy: reqString(item, "returned_by"),
        reason: reqString(item, "reason"),
        totalValue: reqMoney(item, "total_value"),
        payableReduction: reqMoney(item, "payable_reduction"),
        refundReceived: reqMoney(item, "refund_received"),
      };
    }),
    total: reqCount(record, "total"),
    limit: reqCount(record, "limit"),
    offset: reqCount(record, "offset"),
  };
}
