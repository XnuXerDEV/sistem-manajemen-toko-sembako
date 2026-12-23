import { supabase } from "../lib/supabase";
import {
  asRecord,
  isRecord,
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
 * kunci hasil mengikuti migration `20261226100000_supplier_returns.sql`
 * beserta `20261229100000_purchase_return_read_manager.sql`.
 *
 * Kontrak server–klien:
 * - `purchase_return_preview` / `purchase_return_get` TIDAK mengirim nama
 *   produk, SKU, satuan, atau kode batch; data itu diambil dari `purchase_get`
 *   dan dicocokkan lewat `purchase_item_id`.
 * - `purchase_return_create` mengirim `is_full_return` sebagai TEKS
 *   `"true"`/`"false"` (hasil `->>`), sedangkan preview/get mengirim boolean.
 *   Satu pembantu `parseIsFullReturn` menerima keduanya.
 * - `{ok:false}` bisnis (PRT01–PRT04, AUTH2, IDE01, MD02, MD03) dilempar
 *   sebagai `PurchaseReturnServiceError` kind `business` dengan pesan
 *   `KODE: pesan server` apa adanya. Galat jaringan, PostgREST, dan format
 *   respons dibedakan lewat `kind` agar UI dapat menampilkan pesan teknis.
 *
 * Nominal BIGINT Rupiah dinormalkan ke string bilangan bulat; kuantitas
 * ke string desimal kanonik. Buat retur = ADMIN; baca = OWNER/ADMIN; kasir
 * ditolak AUTH2. Tidak ada persetujuan PIN untuk retur supplier.
 */
export type PurchaseReturnErrorKind = "business" | "network" | "parse" | "server";

export class PurchaseReturnServiceError extends Error {
  readonly code?: string;
  readonly details?: Record<string, unknown>;
  readonly kind: PurchaseReturnErrorKind;

  constructor(
    message: string,
    code?: string,
    details?: Record<string, unknown>,
    kind: PurchaseReturnErrorKind = "business",
  ) {
    super(message);
    this.name = "PurchaseReturnServiceError";
    this.code = code;
    this.details = details;
    this.kind = kind;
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
 * Format galat bisnis `{ok:false}`: selalu `KODE: pesan server` apa adanya.
 * Pesan cadangan hanya dipakai bila server mengirim pesan kosong.
 */
export function describePurchaseReturnError(
  code: string | undefined,
  rawMessage: string,
  _details?: Record<string, unknown>,
): string | null {
  const message = rawMessage.trim();
  if (!code) return message || null;
  const body = message || CODE_MESSAGES[code] || "";
  return body ? `${code}: ${body}` : code;
}

/**
 * Panggil RPC dan klasifikasikan kegagalan:
 * - promise ditolak (jaringan/CORS/timeout) -> kind `network`
 * - PostgREST mengembalikan `error` -> kind `server`
 * - body bukan `{ok:boolean}` -> kind `parse`
 * - `{ok:false}` dari server -> kind `business` (pesan `KODE: pesan`)
 */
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
    throw new PurchaseReturnServiceError(
      `Tidak dapat terhubung ke server (${rpcName}): ${detail}. Periksa koneksi lalu coba lagi.`,
      undefined,
      undefined,
      "network",
    );
  }

  if (error) {
    const code = error.code ?? undefined;
    const detail = error.message || "tanpa pesan";
    throw new PurchaseReturnServiceError(
      `Galat server (${rpcName}): ${code ? `${code}: ` : ""}${detail}`,
      code,
      undefined,
      "server",
    );
  }

  if (!isRecord(data) || typeof data.ok !== "boolean") {
    throw new PurchaseReturnServiceError(
      `Respons server tidak valid (${rpcName}): Format respons RPC tidak valid.`,
      undefined,
      undefined,
      "parse",
    );
  }

  const parsed: ParsedRpc<T> = parseRpcResponse<T>(data, null, fallback);
  if (!parsed.ok) {
    throw new PurchaseReturnServiceError(
      describePurchaseReturnError(
        parsed.code,
        parsed.message,
        parsed.details,
      ) ??
        parsed.message ??
        fallback,
      parsed.code,
      parsed.details,
      "business",
    );
  }
  return parsed.data;
}

function invalid(field: string): never {
  throw new RpcFormatError(field);
}

function parseOrThrow<T>(rpcName: string, parse: () => T): T {
  try {
    return parse();
  } catch (cause: unknown) {
    if (cause instanceof PurchaseReturnServiceError) throw cause;
    if (cause instanceof RpcFormatError) {
      throw new PurchaseReturnServiceError(
        `Respons server tidak valid (${rpcName}): ${cause.message}`,
        undefined,
        undefined,
        "parse",
      );
    }
    throw cause;
  }
}

/**
 * Pembantu tunggal `is_full_return`: server mengirim boolean pada preview
 * dan get, tetapi TEKS `"true"`/`"false"` pada create (hasil `->>`).
 */
function parseIsFullReturn(record: Record<string, unknown>): boolean {
  const value = record.is_full_return;
  if (typeof value === "boolean") return value;
  if (value === "true") return true;
  if (value === "false") return false;
  return invalid("is_full_return");
}

/** Kuantitas desimal kanonik: maksimal 3 angka desimal, tanpa nol leading. */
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

function reqQuantity(record: Record<string, unknown>, key: string): string {
  return canonicalQuantity(record[key], key);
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

type PurchaseContext = Awaited<ReturnType<typeof getPurchase>>;
type PurchaseContextItem = PurchaseContext["items"][number];

/** Ambil `purchase_get` untuk nama/SKU/satuan/batch; klasifikasikan galatnya. */
async function loadPurchaseContext(purchaseId: string): Promise<PurchaseContext> {
  try {
    return await getPurchase(purchaseId);
  } catch (cause: unknown) {
    if (cause instanceof PurchaseReturnServiceError) throw cause;
    const candidate = cause as {
      name?: string;
      code?: string;
      message?: string;
      details?: Record<string, unknown>;
    };
    if (candidate?.name === "PurchaseServiceError") {
      const message = candidate.message || "Gagal memuat data pembelian.";
      throw new PurchaseReturnServiceError(
        describePurchaseReturnError(candidate.code, message, candidate.details) ??
          message,
        candidate.code,
        candidate.details,
        "business",
      );
    }
    const detail = cause instanceof Error ? cause.message : String(cause);
    throw new PurchaseReturnServiceError(
      `Gagal memuat data pembelian: ${detail}`,
      undefined,
      undefined,
      "network",
    );
  }
}

function mapItemsByPurchaseItemId(
  purchase: PurchaseContext,
): Map<string, PurchaseContextItem> {
  return new Map(purchase.items.map((item) => [item.purchaseItemId, item]));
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

/**
 * Sisa dapat diretur dihitung klien: `quantity_beli` dikurangi total
 * kuantitas retur sebelumnya (dari `purchase_return_get` tiap retur). Ini
 * setara `quantity_sisa` pada `fn_purchase_return_calculate`
 * (`v_remaining_qty := v_pi.quantity - v_returned_qty`).
 */
export async function purchaseReturnableGet(
  purchaseId: string,
): Promise<PurchaseReturnableResult> {
  const detail = await loadPurchaseContext(purchaseId);

  const returnedByItem = new Map<string, { quantity: string; value: string }>();
  const returnsPage = await purchaseReturnList({ purchaseId });
  for (const ret of returnsPage.items) {
    const retDetail = await fetchReturnDetailRaw(ret.returnId);
    for (const item of retDetail.items) {
      const existing = returnedByItem.get(item.purchaseItemId) ?? {
        quantity: "0",
        value: "0",
      };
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
      quantityReturnable: subtractDecimalText(
        item.quantity,
        returned.quantity,
      ),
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
  batchId: string;
  batchCode: string;
  quantityBeli: string;
  /** Sudah diretur sebelum permintaan ini (`quantity_beli - quantity_sisa`). */
  quantityReturned: string;
  /** Sisa yang dapat diretur sebelum permintaan ini (`quantity_sisa`). */
  quantityReturnable: string;
  quantitySisa: string;
  quantityRetur: string;
  baseQuantityRetur: string;
  valueRetur: string;
  lineNet: string;
  valueSisa: string;
  stokTersedia: string;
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

type PreviewItemRaw = Omit<
  PurchaseReturnPreviewItem,
  | "productName"
  | "sku"
  | "unitCode"
  | "unitName"
  | "batchCode"
  | "quantityReturned"
  | "quantityReturnable"
>;

interface PreviewRaw {
  purchaseId: string;
  docNumber: string;
  totalValue: string;
  payableReduction: string;
  refundReceived: string;
  isFullReturn: boolean;
  sisaUtangSebelum: string;
  items: PreviewItemRaw[];
}

function parsePreviewRaw(record: Record<string, unknown>): PreviewRaw {
  return {
    purchaseId: reqString(record, "purchase_id"),
    docNumber: reqString(record, "doc_number"),
    totalValue: reqMoney(record, "total_value"),
    payableReduction: reqMoney(record, "payable_reduction"),
    refundReceived: reqMoney(record, "refund_received"),
    isFullReturn: parseIsFullReturn(record),
    sisaUtangSebelum: reqMoney(record, "sisa_utang_sebelum"),
    items: reqArray(record, "items").map((value) => {
      const item = asRecord(value, "item pratinjau retur supplier");
      // `allocasi` selalu ada pada keluaran server (ejaan asli `allocasi`).
      reqArray(item, "allocasi");
      return {
        purchaseItemId: reqString(item, "purchase_item_id"),
        productId: reqString(item, "product_id"),
        unitId: reqString(item, "unit_id"),
        batchId: reqString(item, "batch_id"),
        quantityBeli: reqQuantity(item, "quantity_beli"),
        quantityRetur: reqQuantity(item, "quantity_retur"),
        baseQuantityRetur: reqQuantity(item, "base_quantity_retur"),
        quantitySisa: reqQuantity(item, "quantity_sisa"),
        valueRetur: reqMoney(item, "value_retur"),
        lineNet: reqMoney(item, "line_net"),
        valueSisa: reqMoney(item, "value_sisa"),
        stokTersedia: reqQuantity(item, "stok_tersedia"),
      };
    }),
  };
}

export async function purchaseReturnPreview(
  purchaseId: string,
  items: PurchaseReturnItemInput[],
): Promise<PurchaseReturnPreviewResult> {
  const data = await callRpc<unknown>(
    "purchase_return_preview",
    {
      p_purchase_id: purchaseId,
      p_items: items.map((item) => ({
        purchase_item_id: item.purchaseItemId,
        quantity: canonicalQuantity(item.quantity, "quantity"),
      })),
    },
    "Gagal membuat pratinjau retur supplier.",
  );
  const parsed = parseOrThrow("purchase_return_preview", () =>
    parsePreviewRaw(asRecord(data, "pratinjau retur supplier")),
  );
  const purchase = await loadPurchaseContext(parsed.purchaseId || purchaseId);
  const byItemId = mapItemsByPurchaseItemId(purchase);

  const enrichedItems = parsed.items.map((item) => {
    const source = byItemId.get(item.purchaseItemId);
    if (!source) {
      throw new PurchaseReturnServiceError(
        `Respons server tidak valid (purchase_return_preview): Barang ${item.purchaseItemId} tidak ditemukan pada data pembelian.`,
        undefined,
        undefined,
        "parse",
      );
    }
    return {
      ...item,
      unitId: item.unitId || source.unitId,
      productName: source.productName,
      sku: source.sku,
      unitCode: source.unitCode,
      unitName: source.unitName,
      batchCode: source.batchCode,
      quantityReturned: subtractDecimalText(
        item.quantityBeli,
        item.quantitySisa,
      ),
      quantityReturnable: item.quantitySisa,
    };
  });

  return { ...parsed, items: enrichedItems };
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
  const data = await callRpc<unknown>(
    "purchase_return_create",
    {
      p_purchase_id: input.purchaseId,
      p_items: input.items.map((item) => ({
        purchase_item_id: item.purchaseItemId,
        quantity: canonicalQuantity(item.quantity, "quantity"),
      })),
      p_reason: input.reason,
      p_idempotency_key: input.idempotencyKey,
    },
    "Gagal mencatat retur supplier.",
  );
  return parseOrThrow("purchase_return_create", () => {
    const record = asRecord(data, "hasil retur supplier");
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
      isFullReturn: parseIsFullReturn(record),
      idempotencyKey: optString(record, "idempotency_key"),
    };
  });
}

// ---------------------------------------------------------------------------
// Get
// ---------------------------------------------------------------------------

export interface PurchaseReturnItem {
  purchaseReturnItemId: string;
  purchaseItemId: string;
  productId: string;
  productName: string;
  sku: string;
  unitId: string;
  unitCode: string;
  unitName: string;
  batchId: string;
  batchCode: string;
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

type PurchaseReturnItemRaw = Omit<
  PurchaseReturnItem,
  | "productName"
  | "sku"
  | "unitId"
  | "unitCode"
  | "unitName"
  | "batchCode"
>;

interface PurchaseReturnDetailRaw {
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
  items: PurchaseReturnItemRaw[];
  allocations: PurchaseReturnAllocation[];
}

async function fetchReturnDetailRaw(
  returnId: string,
): Promise<PurchaseReturnDetailRaw> {
  const data = await callRpc<unknown>(
    "purchase_return_get",
    { p_return_id: returnId },
    "Gagal memuat detail retur supplier.",
  );
  return parseOrThrow("purchase_return_get", () => {
    const record = asRecord(data, "detail retur supplier");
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
      isFullReturn: parseIsFullReturn(record),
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
  });
}

export async function purchaseReturnGet(
  returnId: string,
): Promise<PurchaseReturnDetail> {
  const raw = await fetchReturnDetailRaw(returnId);
  const purchase = await loadPurchaseContext(raw.purchaseId);
  const byItemId = mapItemsByPurchaseItemId(purchase);
  return {
    ...raw,
    items: raw.items.map((item) => {
      const source = byItemId.get(item.purchaseItemId);
      return {
        ...item,
        productName: source?.productName ?? "-",
        sku: source?.sku ?? "-",
        unitId: source?.unitId ?? "",
        unitCode: source?.unitCode ?? "",
        unitName: source?.unitName ?? "",
        batchCode: source?.batchCode ?? "-",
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
  const data = await callRpc<unknown>(
    "purchase_return_list",
    {
      p_purchase_id: input?.purchaseId ?? null,
      p_from: input?.dateFrom || null,
      p_to: input?.dateTo || null,
      p_limit: input?.limit ?? 50,
      p_offset: input?.offset ?? 0,
    },
    "Gagal memuat daftar retur supplier.",
  );
  return parseOrThrow("purchase_return_list", () => {
    const record = asRecord(data, "daftar retur supplier");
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
  });
}
