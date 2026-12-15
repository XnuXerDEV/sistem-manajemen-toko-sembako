import { supabase } from "../lib/supabase";
import { describeRpcError, unwrapRpcResult } from "../utils/supabaseErrors";

/**
 * Layanan persediaan: membungkus seluruh RPC 5a/5b/5c.
 * Kuantitas dari RPC dinormalkan menjadi string kanonis (mis. "12.5"),
 * uang Rupiah BIGINT menjadi string bilangan bulat.
 * Kunci idempotensi dibuat per aksi oleh pemanggil (halaman) lewat
 * `newIdempotencyKey()`: dipakai ulang saat pengguna mencoba lagi setelah
 * galat jaringan, dan dibuat baru setelah sukses. Bila tidak diberikan,
 * layanan membuat kunci baru untuk panggilan itu.
 */
export class StockServiceError extends Error {
  readonly code?: string;
  readonly details?: Record<string, unknown>;

  constructor(
    message: string,
    code?: string,
    details?: Record<string, unknown>,
  ) {
    super(message);
    this.name = "StockServiceError";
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
  throw new StockServiceError(`Format ${field} dari server tidak valid.`);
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
    if (mapped) throw new StockServiceError(mapped.message, error.code);
    throw new StockServiceError(fallback, error.code);
  }

  const result = unwrapRpcResult<T>(response);
  if (result.ok) return result.data;
  throw new StockServiceError(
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

function reqBool(record: Record<string, unknown>, key: string): boolean {
  const value = record[key];
  if (typeof value !== "boolean") invalid(key);
  return value as boolean;
}

/** Kuantitas dari RPC (angka atau string) -> string kanonis tanpa nol ekor. */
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

/** Uang BIGINT Rupiah -> string bilangan bulat; null tetap null. */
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
// 5a — Stok awal, status batch, ringkasan, daftar batch, kartu stok
// ---------------------------------------------------------------------------

export interface OpeningItemInput {
  productId: string;
  locationCode?: "WAREHOUSE" | "STORE";
  locationId?: string;
  quantity: string | number;
  unitCost: string | number;
  receivedAt?: string | null;
  expiresAt?: string | null;
  notes?: string | null;
}

export interface OpeningResultItem {
  batchId: string;
  batchCode: string;
  productId: string;
  locationId: string;
  locationCode: string;
  quantity: string;
  unitCost: string;
  value: string;
  receivedAt: string;
  expiresAt: string | null;
}

export interface OpeningResult {
  batchCount: number;
  totalValue: string;
  items: OpeningResultItem[];
  idempotencyKey: string | null;
}

export async function recordStockOpening(input: {
  items: OpeningItemInput[];
  idempotencyKey?: string;
}): Promise<OpeningResult> {
  const { data, error } = await supabase.rpc("stock_opening_record", {
    p_items: input.items.map((item) => ({
      product_id: item.productId,
      ...(item.locationId ? { location_id: item.locationId } : {}),
      ...(item.locationCode ? { location_code: item.locationCode } : {}),
      quantity: String(item.quantity),
      unit_cost: String(item.unitCost),
      ...(item.receivedAt ? { received_at: item.receivedAt } : {}),
      ...(item.expiresAt ? { expires_at: item.expiresAt } : {}),
      ...(item.notes ? { notes: item.notes } : {}),
    })),
    p_idempotency_key: input.idempotencyKey ?? newIdempotencyKey(),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal mencatat stok awal."),
    "hasil stok awal",
  );
  return {
    batchCount: reqCount(record, "batch_count"),
    totalValue: reqMoney(record, "total_value"),
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item stok awal");
      return {
        batchId: reqString(item, "batch_id"),
        batchCode: reqString(item, "batch_code"),
        productId: reqString(item, "product_id"),
        locationId: reqString(item, "location_id"),
        locationCode: reqString(item, "location_code"),
        quantity: reqQuantity(item, "quantity"),
        unitCost: reqMoney(item, "unit_cost"),
        value: reqMoney(item, "value"),
        receivedAt: reqString(item, "received_at"),
        expiresAt: optString(item, "expires_at"),
      };
    }),
    idempotencyKey: optString(record, "idempotency_key"),
  };
}

export type StockBatchStatus = "AVAILABLE" | "QUARANTINE" | "DAMAGED" | "EXPIRED";

export interface BatchStatusResult {
  batchId: string;
  batchCode: string;
  status: string;
  updatedAt: string;
}

export async function setStockBatchStatus(input: {
  batchId: string;
  status: StockBatchStatus;
  reason: string;
}): Promise<BatchStatusResult> {
  const { data, error } = await supabase.rpc("stock_batch_set_status", {
    p_batch_id: input.batchId,
    p_status: input.status,
    p_reason: input.reason.trim(),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal mengubah status batch."),
    "hasil status batch",
  );
  return {
    batchId: reqString(record, "batch_id"),
    batchCode: reqString(record, "batch_code"),
    status: reqString(record, "status"),
    updatedAt: reqString(record, "updated_at"),
  };
}

export type StockSummaryFilter = "ALL" | "LOW" | "EXPIRING" | "OUT";

export interface StockSummaryItem {
  productId: string;
  sku: string;
  name: string;
  baseUnitId: string;
  baseUnitCode: string;
  baseUnitName: string;
  minStock: string;
  warehouseQty: string;
  storeQty: string;
  totalQty: string;
  inventoryValue: string | null;
  isLow: boolean;
  isOut: boolean;
  hasExpiring: boolean;
  nearestExpiry: string | null;
  status: string;
}

export interface StockSummaryPage {
  items: StockSummaryItem[];
  total: number;
  counts: { all: number; low: number; expiring: number; out: number };
  limit: number;
  offset: number;
}

export async function listStockSummary(input: {
  search?: string;
  filter?: StockSummaryFilter;
  limit?: number;
  offset?: number;
}): Promise<StockSummaryPage> {
  const { data, error } = await supabase.rpc("stock_summary_list", {
    p_search: input.search?.trim() || null,
    p_filter: input.filter ?? "ALL",
    p_limit: input.limit ?? PAGE_DEFAULT,
    p_offset: input.offset ?? 0,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat ringkasan stok."),
    "ringkasan stok",
  );
  const counts = asRecord(record.counts, "counts ringkasan");
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item ringkasan stok");
      return {
        productId: reqString(item, "product_id"),
        sku: reqString(item, "sku"),
        name: reqString(item, "name"),
        baseUnitId: reqString(item, "base_unit_id"),
        baseUnitCode: reqString(item, "base_unit_code"),
        baseUnitName: reqString(item, "base_unit_name"),
        minStock: reqQuantity(item, "min_stock"),
        warehouseQty: reqQuantity(item, "warehouse_qty"),
        storeQty: reqQuantity(item, "store_qty"),
        totalQty: reqQuantity(item, "total_qty"),
        inventoryValue: moneyText(item.inventory_value, "inventory_value"),
        isLow: reqBool(item, "is_low"),
        isOut: reqBool(item, "is_out"),
        hasExpiring: reqBool(item, "has_expiring"),
        nearestExpiry: optString(item, "nearest_expiry"),
        status: reqString(item, "status"),
      };
    }),
    total: reqCount(record, "total"),
    counts: {
      all: reqCount(counts, "all"),
      low: reqCount(counts, "low"),
      expiring: reqCount(counts, "expiring"),
      out: reqCount(counts, "out"),
    },
    limit: reqCount(record, "limit"),
    offset: reqCount(record, "offset"),
  };
}

export type StockLocationFilter = "ALL" | "WAREHOUSE" | "STORE";
export type StockBatchListFilter = "ALL" | StockBatchStatus;

export interface StockBatchItem {
  batchId: string;
  batchCode: string;
  productId: string;
  source: string;
  sourceRef: string | null;
  unitCost: string;
  quantityReceived: string;
  receivedAt: string;
  expiresAt: string | null;
  status: string;
  notes: string | null;
  warehouseQty: string;
  storeQty: string;
  totalQty: string;
  fifoRank: number | null;
  sellable: boolean;
}

export interface StockBatchPage {
  items: StockBatchItem[];
  total: number;
  limit: number;
  offset: number;
}

export async function listStockBatches(input: {
  productId: string;
  location?: StockLocationFilter;
  status?: StockBatchListFilter;
  limit?: number;
  offset?: number;
}): Promise<StockBatchPage> {
  const { data, error } = await supabase.rpc("stock_batch_list", {
    p_product_id: input.productId,
    p_location: input.location ?? "ALL",
    p_status: input.status ?? "ALL",
    p_limit: input.limit ?? PAGE_DEFAULT,
    p_offset: input.offset ?? 0,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat daftar batch."),
    "daftar batch",
  );
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item batch");
      const rank = item.fifo_rank;
      return {
        batchId: reqString(item, "batch_id"),
        batchCode: reqString(item, "batch_code"),
        productId: reqString(item, "product_id"),
        source: reqString(item, "source"),
        sourceRef: optString(item, "source_ref"),
        unitCost: reqMoney(item, "unit_cost"),
        quantityReceived: reqQuantity(item, "quantity_received"),
        receivedAt: reqString(item, "received_at"),
        expiresAt: optString(item, "expires_at"),
        status: reqString(item, "status"),
        notes: optString(item, "notes"),
        warehouseQty: reqQuantity(item, "warehouse_qty"),
        storeQty: reqQuantity(item, "store_qty"),
        totalQty: reqQuantity(item, "total_qty"),
        fifoRank:
          rank === null || rank === undefined
            ? null
            : reqCount(item, "fifo_rank"),
        sellable: reqBool(item, "sellable"),
      };
    }),
    total: reqCount(record, "total"),
    limit: reqCount(record, "limit"),
    offset: reqCount(record, "offset"),
  };
}

export interface StockCardItem {
  movementId: string;
  movementAt: string;
  movementAtWib: string;
  movementDateWib: string;
  movementType: string;
  locationCode: string;
  locationName: string;
  batchId: string;
  batchCode: string;
  quantityDelta: string;
  balanceAfter: string;
  referenceType: string | null;
  referenceId: string | null;
  reason: string | null;
  actorUserId: string | null;
  actorName: string | null;
}

export interface StockCardPage {
  items: StockCardItem[];
  total: number;
  limit: number;
  offset: number;
}

export async function listStockCard(input: {
  productId: string;
  batchId?: string | null;
  location?: StockLocationFilter;
  limit?: number;
  offset?: number;
}): Promise<StockCardPage> {
  const { data, error } = await supabase.rpc("stock_card_list", {
    p_product_id: input.productId,
    p_batch_id: input.batchId ?? null,
    p_location: input.location ?? "ALL",
    p_limit: input.limit ?? PAGE_DEFAULT,
    p_offset: input.offset ?? 0,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat kartu stok."),
    "kartu stok",
  );
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item kartu stok");
      return {
        movementId: reqString(item, "movement_id"),
        movementAt: reqString(item, "movement_at"),
        movementAtWib: reqString(item, "movement_at_wib"),
        movementDateWib: reqString(item, "movement_date_wib"),
        movementType: reqString(item, "movement_type"),
        locationCode: reqString(item, "location_code"),
        locationName: reqString(item, "location_name"),
        batchId: reqString(item, "batch_id"),
        batchCode: reqString(item, "batch_code"),
        quantityDelta: reqQuantity(item, "quantity_delta"),
        balanceAfter: reqQuantity(item, "balance_after"),
        referenceType: optString(item, "reference_type"),
        referenceId: optString(item, "reference_id"),
        reason: optString(item, "reason"),
        actorUserId: optString(item, "actor_user_id"),
        actorName: optString(item, "actor_name"),
      };
    }),
    total: reqCount(record, "total"),
    limit: reqCount(record, "limit"),
    offset: reqCount(record, "offset"),
  };
}

// ---------------------------------------------------------------------------
// 5b — Pemindahan stok dan permintaan kasir
// ---------------------------------------------------------------------------

export type StockTransferDirection =
  | "WAREHOUSE_TO_STORE"
  | "STORE_TO_WAREHOUSE";

export interface StockTransferPreviewAllocation {
  batchId: string;
  batchCode: string;
  quantity: string;
  unitCost: string;
  receivedAt: string;
  expiresAt: string | null;
}

export interface StockTransferPreviewItem {
  productId: string;
  productName: string;
  sku: string;
  quantity: string;
  available: string | null;
  unitCode: string | null;
  unitName: string | null;
  allocations: StockTransferPreviewAllocation[];
  error: { code: string; message: string; available: string | null } | null;
}

export interface StockTransferPreview {
  direction: string;
  fromLocationCode: string;
  toLocationCode: string;
  items: StockTransferPreviewItem[];
}

export async function previewStockTransfer(input: {
  direction: StockTransferDirection;
  items: { productId: string; quantity: string | number }[];
}): Promise<StockTransferPreview> {
  const { data, error } = await supabase.rpc("stock_transfer_preview", {
    p_direction: input.direction,
    p_items: input.items.map((item) => ({
      product_id: item.productId,
      quantity: String(item.quantity),
    })),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal membuat pratinjau pemindahan."),
    "pratinjau pemindahan",
  );
  return {
    direction: reqString(record, "direction"),
    fromLocationCode: reqString(record, "from_location_code"),
    toLocationCode: reqString(record, "to_location_code"),
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item pratinjau");
      const rawError = item.error;
      return {
        productId: reqString(item, "product_id"),
        productName: reqString(item, "product_name"),
        sku: reqString(item, "sku"),
        quantity: reqQuantity(item, "quantity"),
        available:
          item.available === null || item.available === undefined
            ? null
            : quantityText(item.available, "available"),
        unitCode: optString(item, "unit_code"),
        unitName: optString(item, "unit_name"),
        allocations: reqArray(item, "allocations").map((allocValue) => {
          const alloc = asRecord(allocValue, "alokasi pratinjau");
          return {
            batchId: reqString(alloc, "batch_id"),
            batchCode: reqString(alloc, "batch_code"),
            quantity: reqQuantity(alloc, "quantity"),
            unitCost: reqMoney(alloc, "unit_cost"),
            receivedAt: reqString(alloc, "received_at"),
            expiresAt: optString(alloc, "expires_at"),
          };
        }),
        error:
          rawError === null || rawError === undefined
            ? null
            : (() => {
                const e = asRecord(rawError, "galat pratinjau");
                return {
                  code: reqString(e, "code"),
                  message: reqString(e, "message"),
                  available:
                    e.available === null || e.available === undefined
                      ? null
                      : quantityText(e.available, "available"),
                };
              })(),
      };
    }),
  };
}

export interface StockTransferAllocation {
  batchId: string;
  batchCode: string;
  quantity: string;
  unitCost: string;
  receivedAt: string | null;
  expiresAt?: string | null;
  allocationId?: string;
}

export interface StockTransferItem {
  transferItemId: string;
  productId: string;
  quantity: string;
  allocations: StockTransferAllocation[];
}

export interface StockTransferResult {
  transferId: string;
  docNumber: string;
  direction: string;
  fromLocationCode: string;
  toLocationCode: string;
  requestId: string | null;
  note: string | null;
  items: StockTransferItem[];
  itemCount: number;
  idempotencyKey: string | null;
}

export async function createStockTransfer(input: {
  direction: StockTransferDirection;
  items: { productId: string; quantity: string | number }[];
  note?: string | null;
  requestId?: string | null;
  idempotencyKey?: string;
}): Promise<StockTransferResult> {
  const { data, error } = await supabase.rpc("stock_transfer_create", {
    p_direction: input.direction,
    p_items: input.items.map((item) => ({
      product_id: item.productId,
      quantity: String(item.quantity),
    })),
    p_note: input.note?.trim() || null,
    p_request_id: input.requestId ?? null,
    p_idempotency_key: input.idempotencyKey ?? newIdempotencyKey(),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal membuat pemindahan stok."),
    "hasil pemindahan",
  );
  return {
    transferId: reqString(record, "transfer_id"),
    docNumber: reqString(record, "doc_number"),
    direction: reqString(record, "direction"),
    fromLocationCode: reqString(record, "from_location_code"),
    toLocationCode: reqString(record, "to_location_code"),
    requestId: optString(record, "request_id"),
    note: optString(record, "note"),
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item pemindahan");
      return {
        transferItemId: reqString(item, "transfer_item_id"),
        productId: reqString(item, "product_id"),
        quantity: reqQuantity(item, "quantity"),
        allocations: reqArray(item, "allocations").map((allocValue) => {
          const alloc = asRecord(allocValue, "alokasi pemindahan");
          return {
            batchId: reqString(alloc, "batch_id"),
            batchCode: reqString(alloc, "batch_code"),
            quantity: reqQuantity(alloc, "quantity"),
            unitCost: reqMoney(alloc, "unit_cost"),
            receivedAt: optString(alloc, "received_at"),
          };
        }),
      };
    }),
    itemCount: reqCount(record, "item_count"),
    idempotencyKey: optString(record, "idempotency_key"),
  };
}

export interface StockTransferListItem {
  transferId: string;
  docNumber: string;
  direction: string;
  createdAt: string;
  itemCount: number;
  createdBy: string;
  createdByName: string | null;
  requestId: string | null;
  requestNumber: string | null;
}

export interface StockTransferListPage {
  items: StockTransferListItem[];
  total: number;
  limit: number;
  offset: number;
}

export async function listStockTransfers(input?: {
  limit?: number;
  offset?: number;
}): Promise<StockTransferListPage> {
  const { data, error } = await supabase.rpc("stock_transfer_list", {
    p_limit: input?.limit ?? PAGE_DEFAULT,
    p_offset: input?.offset ?? 0,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat daftar pemindahan."),
    "daftar pemindahan",
  );
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item daftar pemindahan");
      return {
        transferId: reqString(item, "transfer_id"),
        docNumber: reqString(item, "doc_number"),
        direction: reqString(item, "direction"),
        createdAt: reqString(item, "created_at"),
        itemCount: reqCount(item, "item_count"),
        createdBy: reqString(item, "created_by"),
        createdByName: optString(item, "created_by_name"),
        requestId: optString(item, "request_id"),
        requestNumber: optString(item, "request_number"),
      };
    }),
    total: reqCount(record, "total"),
    limit: reqCount(record, "limit"),
    offset: reqCount(record, "offset"),
  };
}

export interface StockTransferDetailItem extends StockTransferItem {
  productName: string;
  sku: string;
}

export interface StockTransferDetail {
  transferId: string;
  docNumber: string;
  direction: string;
  fromLocationCode: string;
  fromLocationName: string;
  toLocationCode: string;
  toLocationName: string;
  requestId: string | null;
  requestNumber: string | null;
  note: string | null;
  createdAt: string;
  createdBy: string;
  createdByName: string | null;
  items: StockTransferDetailItem[];
}

export async function getStockTransfer(
  transferId: string,
): Promise<StockTransferDetail> {
  const { data, error } = await supabase.rpc("stock_transfer_get", {
    p_transfer_id: transferId,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat detail pemindahan."),
    "detail pemindahan",
  );
  return {
    transferId: reqString(record, "transfer_id"),
    docNumber: reqString(record, "doc_number"),
    direction: reqString(record, "direction"),
    fromLocationCode: reqString(record, "from_location_code"),
    fromLocationName: reqString(record, "from_location_name"),
    toLocationCode: reqString(record, "to_location_code"),
    toLocationName: reqString(record, "to_location_name"),
    requestId: optString(record, "request_id"),
    requestNumber: optString(record, "request_number"),
    note: optString(record, "note"),
    createdAt: reqString(record, "created_at"),
    createdBy: reqString(record, "created_by"),
    createdByName: optString(record, "created_by_name"),
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item detail pemindahan");
      return {
        transferItemId: reqString(item, "transfer_item_id"),
        productId: reqString(item, "product_id"),
        productName: reqString(item, "product_name"),
        sku: reqString(item, "sku"),
        quantity: reqQuantity(item, "quantity"),
        allocations: reqArray(item, "allocations").map((allocValue) => {
          const alloc = asRecord(allocValue, "alokasi detail");
          return {
            allocationId: reqString(alloc, "allocation_id"),
            batchId: reqString(alloc, "batch_id"),
            batchCode: reqString(alloc, "batch_code"),
            quantity: reqQuantity(alloc, "quantity"),
            unitCost: reqMoney(alloc, "unit_cost"),
            receivedAt: optString(alloc, "received_at"),
            expiresAt: optString(alloc, "expires_at"),
          };
        }),
      };
    }),
  };
}

export interface StockTransferRequestResult {
  requestId: string;
  requestNumber: string;
  status: string;
  note: string | null;
  items: { productId: string; quantity: string }[];
  itemCount: number;
  idempotencyKey: string | null;
}

export async function createStockTransferRequest(input: {
  items: { productId: string; quantity: string | number }[];
  note?: string | null;
  idempotencyKey?: string;
}): Promise<StockTransferRequestResult> {
  const { data, error } = await supabase.rpc("stock_transfer_request_create", {
    p_items: input.items.map((item) => ({
      product_id: item.productId,
      quantity: String(item.quantity),
    })),
    p_note: input.note?.trim() || null,
    p_idempotency_key: input.idempotencyKey ?? newIdempotencyKey(),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal membuat permintaan pemindahan."),
    "hasil permintaan",
  );
  return {
    requestId: reqString(record, "request_id"),
    requestNumber: reqString(record, "request_number"),
    status: reqString(record, "status"),
    note: optString(record, "note"),
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item permintaan");
      return {
        productId: reqString(item, "product_id"),
        quantity: reqQuantity(item, "quantity"),
      };
    }),
    itemCount: reqCount(record, "item_count"),
    idempotencyKey: optString(record, "idempotency_key"),
  };
}

export type StockTransferRequestStatusFilter =
  | "ALL"
  | "PENDING"
  | "APPROVED"
  | "REJECTED";

export interface StockTransferRequestListItem {
  requestId: string;
  requestNumber: string;
  requestedBy: string;
  requestedByName: string | null;
  note: string | null;
  status: string;
  decisionReason: string | null;
  decidedBy: string | null;
  decidedByName: string | null;
  decidedAt: string | null;
  transferId: string | null;
  transferDocNumber: string | null;
  createdAt: string;
  itemCount: number;
  items: {
    productId: string;
    productName: string;
    sku: string;
    quantity: string;
    unitCode: string;
    unitName: string;
  }[];
}

export interface StockTransferRequestListPage {
  items: StockTransferRequestListItem[];
  total: number;
  counts: { all: number; pending: number; approved: number; rejected: number };
  limit: number;
  offset: number;
}

export async function listStockTransferRequests(input?: {
  status?: StockTransferRequestStatusFilter;
  limit?: number;
  offset?: number;
}): Promise<StockTransferRequestListPage> {
  const { data, error } = await supabase.rpc("stock_transfer_request_list", {
    p_status: input?.status ?? "ALL",
    p_limit: input?.limit ?? PAGE_DEFAULT,
    p_offset: input?.offset ?? 0,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat daftar permintaan."),
    "daftar permintaan",
  );
  const counts = asRecord(record.counts, "counts permintaan");
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item daftar permintaan");
      return {
        requestId: reqString(item, "request_id"),
        requestNumber: reqString(item, "request_number"),
        requestedBy: reqString(item, "requested_by"),
        requestedByName: optString(item, "requested_by_name"),
        note: optString(item, "note"),
        status: reqString(item, "status"),
        decisionReason: optString(item, "decision_reason"),
        decidedBy: optString(item, "decided_by"),
        decidedByName: optString(item, "decided_by_name"),
        decidedAt: optString(item, "decided_at"),
        transferId: optString(item, "transfer_id"),
        transferDocNumber: optString(item, "transfer_doc_number"),
        createdAt: reqString(item, "created_at"),
        itemCount: reqCount(item, "item_count"),
        items: reqArray(item, "items").map((innerValue) => {
          const inner = asRecord(innerValue, "baris item permintaan");
          return {
            productId: reqString(inner, "product_id"),
            productName: reqString(inner, "product_name"),
            sku: reqString(inner, "sku"),
            quantity: reqQuantity(inner, "quantity"),
            unitCode: reqString(inner, "unit_code"),
            unitName: reqString(inner, "unit_name"),
          };
        }),
      };
    }),
    total: reqCount(record, "total"),
    counts: {
      all: reqCount(counts, "all"),
      pending: reqCount(counts, "pending"),
      approved: reqCount(counts, "approved"),
      rejected: reqCount(counts, "rejected"),
    },
    limit: reqCount(record, "limit"),
    offset: reqCount(record, "offset"),
  };
}

export interface StockTransferRequestRejectResult {
  requestId: string;
  requestNumber: string;
  status: string;
  decisionReason: string | null;
  decidedBy: string | null;
  decidedAt: string | null;
}

export async function rejectStockTransferRequest(input: {
  requestId: string;
  reason: string;
}): Promise<StockTransferRequestRejectResult> {
  const { data, error } = await supabase.rpc("stock_transfer_request_reject", {
    p_request_id: input.requestId,
    p_reason: input.reason.trim(),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal menolak permintaan."),
    "hasil penolakan permintaan",
  );
  return {
    requestId: reqString(record, "request_id"),
    requestNumber: reqString(record, "request_number"),
    status: reqString(record, "status"),
    decisionReason: optString(record, "decision_reason"),
    decidedBy: optString(record, "decided_by"),
    decidedAt: optString(record, "decided_at"),
  };
}

// ---------------------------------------------------------------------------
// 5c — Stok opname
// ---------------------------------------------------------------------------

export type StockCountLocation = "WAREHOUSE" | "STORE";
export type StockCountStatus = "IN_PROGRESS" | "APPROVED" | "CANCELLED";

export interface StockCountItem {
  itemId: string;
  batchId: string;
  batchCode: string;
  productId: string;
  productName: string;
  sku: string;
  unitCode: string;
  unitName: string;
  batchStatus: string;
  systemQty: string;
  physicalQty: string | null;
  reason: string | null;
  unitCost: string;
  expiresAt: string | null;
}

export interface StockCountStartResult {
  countId: string;
  docNumber: string;
  locationCode: string;
  locationId: string;
  status: string;
  note: string | null;
  startedBy: string;
  itemCount: number;
  items: StockCountItem[];
  idempotencyKey: string | null;
}

function parseCountItem(value: unknown): StockCountItem {
  const item = asRecord(value, "item opname");
  return {
    itemId: reqString(item, "item_id"),
    batchId: reqString(item, "batch_id"),
    batchCode: reqString(item, "batch_code"),
    productId: reqString(item, "product_id"),
    productName: reqString(item, "product_name"),
    sku: reqString(item, "sku"),
    unitCode: reqString(item, "unit_code"),
    unitName: reqString(item, "unit_name"),
    batchStatus: reqString(item, "batch_status"),
    systemQty: reqQuantity(item, "system_qty"),
    physicalQty:
      item.physical_qty === null || item.physical_qty === undefined
        ? null
        : quantityText(item.physical_qty, "physical_qty"),
    reason: optString(item, "reason"),
    unitCost: reqMoney(item, "unit_cost"),
    expiresAt: optString(item, "expires_at"),
  };
}

export async function startStockCount(input: {
  location: StockCountLocation;
  note?: string | null;
  idempotencyKey?: string;
}): Promise<StockCountStartResult> {
  const { data, error } = await supabase.rpc("stock_count_start", {
    p_location: input.location,
    p_note: input.note?.trim() || null,
    p_idempotency_key: input.idempotencyKey ?? newIdempotencyKey(),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memulai stok opname."),
    "hasil mulai opname",
  );
  return {
    countId: reqString(record, "count_id"),
    docNumber: reqString(record, "doc_number"),
    locationCode: reqString(record, "location_code"),
    locationId: reqString(record, "location_id"),
    status: reqString(record, "status"),
    note: optString(record, "note"),
    startedBy: reqString(record, "started_by"),
    itemCount: reqCount(record, "item_count"),
    items: reqArray(record, "items").map(parseCountItem),
    idempotencyKey: optString(record, "idempotency_key"),
  };
}

export interface StockCountSaveResult {
  countId: string;
  docNumber: string;
  status: string;
  savedCount: number;
  items: {
    batchId: string;
    systemQty: string;
    physicalQty: string;
    difference: string;
    reason: string | null;
  }[];
}

export async function saveStockCount(input: {
  countId: string;
  items: {
    batchId: string;
    physicalQty: string | number;
    reason?: string | null;
  }[];
}): Promise<StockCountSaveResult> {
  const { data, error } = await supabase.rpc("stock_count_save", {
    p_count_id: input.countId,
    p_items: input.items.map((item) => ({
      batch_id: item.batchId,
      physical_qty: String(item.physicalQty),
      ...(item.reason ? { reason: item.reason } : {}),
    })),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal menyimpan hitung opname."),
    "hasil simpan opname",
  );
  return {
    countId: reqString(record, "count_id"),
    docNumber: reqString(record, "doc_number"),
    status: reqString(record, "status"),
    savedCount: reqCount(record, "saved_count"),
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item hasil simpan opname");
      return {
        batchId: reqString(item, "batch_id"),
        systemQty: reqQuantity(item, "system_qty"),
        physicalQty: reqQuantity(item, "physical_qty"),
        difference: reqQuantity(item, "difference"),
        reason: optString(item, "reason"),
      };
    }),
  };
}

export interface StockCountApproveResult {
  countId: string;
  docNumber: string;
  locationId: string;
  status: string;
  decidedBy: string | null;
  decidedAt: string | null;
  items: {
    itemId: string;
    batchId: string;
    batchCode: string;
    productId: string;
    systemQty: string;
    physicalQty: string;
    difference: string;
    movementType: string | null;
    unitCost: string;
    valueDifference: string;
    reason: string | null;
  }[];
  itemCount: number;
  differenceCount: number;
  totalDifferenceValue: string;
  idempotencyKey: string | null;
}

export async function approveStockCount(input: {
  countId: string;
  idempotencyKey?: string;
}): Promise<StockCountApproveResult> {
  const { data, error } = await supabase.rpc("stock_count_approve", {
    p_count_id: input.countId,
    p_idempotency_key: input.idempotencyKey ?? newIdempotencyKey(),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal menyetujui stok opname."),
    "hasil persetujuan opname",
  );
  return {
    countId: reqString(record, "count_id"),
    docNumber: reqString(record, "doc_number"),
    locationId: reqString(record, "location_id"),
    status: reqString(record, "status"),
    decidedBy: optString(record, "decided_by"),
    decidedAt: optString(record, "decided_at"),
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item persetujuan opname");
      return {
        itemId: reqString(item, "item_id"),
        batchId: reqString(item, "batch_id"),
        batchCode: reqString(item, "batch_code"),
        productId: reqString(item, "product_id"),
        systemQty: reqQuantity(item, "system_qty"),
        physicalQty: reqQuantity(item, "physical_qty"),
        difference: reqQuantity(item, "difference"),
        movementType: optString(item, "movement_type"),
        unitCost: reqMoney(item, "unit_cost"),
        valueDifference: reqMoney(item, "value_difference"),
        reason: optString(item, "reason"),
      };
    }),
    itemCount: reqCount(record, "item_count"),
    differenceCount: reqCount(record, "difference_count"),
    totalDifferenceValue: reqMoney(record, "total_difference_value"),
    idempotencyKey: optString(record, "idempotency_key"),
  };
}

export interface StockCountCancelResult {
  countId: string;
  docNumber: string;
  status: string;
  cancelReason: string | null;
  decidedBy: string | null;
  decidedAt: string | null;
}

export async function cancelStockCount(input: {
  countId: string;
  reason: string;
}): Promise<StockCountCancelResult> {
  const { data, error } = await supabase.rpc("stock_count_cancel", {
    p_count_id: input.countId,
    p_reason: input.reason.trim(),
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal membatalkan stok opname."),
    "hasil pembatalan opname",
  );
  return {
    countId: reqString(record, "count_id"),
    docNumber: reqString(record, "doc_number"),
    status: reqString(record, "status"),
    cancelReason: optString(record, "cancel_reason"),
    decidedBy: optString(record, "decided_by"),
    decidedAt: optString(record, "decided_at"),
  };
}

export type StockCountListStatus = "ALL" | StockCountStatus;

export interface StockCountListItem {
  countId: string;
  docNumber: string;
  locationCode: string;
  locationName: string;
  status: string;
  startedAt: string;
  startedBy: string;
  startedByName: string | null;
  decidedBy: string | null;
  decidedAt: string | null;
  cancelReason: string | null;
  note: string | null;
  itemCount: number;
  differenceCount: number;
  totalDifferenceValue: string;
}

export interface StockCountListPage {
  items: StockCountListItem[];
  total: number;
  counts: { all: number; inProgress: number; approved: number; cancelled: number };
  limit: number;
  offset: number;
}

export async function listStockCounts(input?: {
  location?: StockCountLocation | null;
  status?: StockCountListStatus;
  limit?: number;
  offset?: number;
}): Promise<StockCountListPage> {
  const { data, error } = await supabase.rpc("stock_count_list", {
    p_location: input?.location ?? null,
    p_status: input?.status ?? "ALL",
    p_limit: input?.limit ?? PAGE_DEFAULT,
    p_offset: input?.offset ?? 0,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat daftar opname."),
    "daftar opname",
  );
  const counts = asRecord(record.counts, "counts opname");
  return {
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item daftar opname");
      return {
        countId: reqString(item, "count_id"),
        docNumber: reqString(item, "doc_number"),
        locationCode: reqString(item, "location_code"),
        locationName: reqString(item, "location_name"),
        status: reqString(item, "status"),
        startedAt: reqString(item, "started_at"),
        startedBy: reqString(item, "started_by"),
        startedByName: optString(item, "started_by_name"),
        decidedBy: optString(item, "decided_by"),
        decidedAt: optString(item, "decided_at"),
        cancelReason: optString(item, "cancel_reason"),
        note: optString(item, "note"),
        itemCount: reqCount(item, "item_count"),
        differenceCount: reqCount(item, "difference_count"),
        totalDifferenceValue: reqMoney(item, "total_difference_value"),
      };
    }),
    total: reqCount(record, "total"),
    counts: {
      all: reqCount(counts, "all"),
      inProgress: reqCount(counts, "in_progress"),
      approved: reqCount(counts, "approved"),
      cancelled: reqCount(counts, "cancelled"),
    },
    limit: reqCount(record, "limit"),
    offset: reqCount(record, "offset"),
  };
}

export interface StockCountDetailItem extends Omit<StockCountItem, "systemQty"> {
  systemQty: string;
  physicalQty: string | null;
  difference: string | null;
}

export interface StockCountDetail {
  countId: string;
  docNumber: string;
  locationId: string;
  locationCode: string;
  locationName: string;
  status: string;
  note: string | null;
  startedBy: string;
  startedByName: string | null;
  startedAt: string;
  decidedBy: string | null;
  decidedByName: string | null;
  decidedAt: string | null;
  cancelReason: string | null;
  items: StockCountDetailItem[];
  summary: {
    itemCount: number;
    filledCount: number;
    differenceCount: number;
    totalDifferenceValue: string;
  };
}

export async function getStockCount(
  countId: string,
): Promise<StockCountDetail> {
  const { data, error } = await supabase.rpc("stock_count_get", {
    p_count_id: countId,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat detail opname."),
    "detail opname",
  );
  const summary = asRecord(record.summary, "ringkasan opname");
  return {
    countId: reqString(record, "count_id"),
    docNumber: reqString(record, "doc_number"),
    locationId: reqString(record, "location_id"),
    locationCode: reqString(record, "location_code"),
    locationName: reqString(record, "location_name"),
    status: reqString(record, "status"),
    note: optString(record, "note"),
    startedBy: reqString(record, "started_by"),
    startedByName: optString(record, "started_by_name"),
    startedAt: reqString(record, "started_at"),
    decidedBy: optString(record, "decided_by"),
    decidedByName: optString(record, "decided_by_name"),
    decidedAt: optString(record, "decided_at"),
    cancelReason: optString(record, "cancel_reason"),
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item detail opname");
      return {
        ...parseCountItem(item),
        difference:
          item.difference === null || item.difference === undefined
            ? null
            : quantityText(item.difference, "difference"),
      };
    }),
    summary: {
      itemCount: reqCount(summary, "item_count"),
      filledCount: reqCount(summary, "filled_count"),
      differenceCount: reqCount(summary, "difference_count"),
      totalDifferenceValue: reqMoney(summary, "total_difference_value"),
    },
  };
}
