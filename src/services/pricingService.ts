import type { PostgrestError } from "@supabase/supabase-js";
import { supabase } from "../lib/supabase";
import { describeRpcError, unwrapRpcResult } from "../utils/supabaseErrors";

export type PriceType = "NORMAL" | "WHOLESALE";

export interface ProductPrice {
  id: string;
  product_id: string;
  price_type: PriceType;
  unit_id: string;
  min_quantity: string | null;
  price: string;
  is_active: boolean;
  updated_at: string;
  updated_by: string;
}

export interface PriceHistory {
  id: string;
  product_id: string;
  price_type: PriceType;
  unit_id: string;
  min_quantity: string | null;
  old_price: string | null;
  new_price: string;
  reason: string;
  changed_by: string;
  changed_at: string;
}

export interface PriceHistoryPage {
  items: PriceHistory[];
  hasMore: boolean;
}

export interface ProductCost {
  product_id: string;
  reference_cost: string | null;
  updated_at: string | null;
  updated_by: string | null;
  sku: string;
  name: string;
}

export interface PricingSettings {
  min_margin_percent: string | null;
  updated_at: string;
  updated_by: string | null;
}

export interface MarginLowWarning {
  code: "MARGIN_LOW";
  message: string;
  margin_percent: string;
  min_margin_percent: string;
}

export interface PriceBelowCostWarning {
  code: "PRICE_BELOW_COST";
  price_id: string;
  price_type: PriceType | null;
  unit_id: string;
  min_quantity?: string | null;
  price?: string;
  floor_price?: string;
  price_source?: string;
  customer_id?: string;
}

export class PricingServiceError extends Error {
  readonly code?: string;

  constructor(message: string, code?: string) {
    super(message);
    this.name = "PricingServiceError";
    this.code = code;
  }
}

const HISTORY_PAGE_SIZE = 50;

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

function responseCode(response: unknown): string | undefined {
  if (!isRecord(response)) return undefined;
  if (typeof response.code === "string") return response.code;
  if (isRecord(response.error) && typeof response.error.code === "string") {
    return response.error.code;
  }
  return undefined;
}

function serverMessage(response: unknown): string | undefined {
  if (!isRecord(response)) return undefined;
  if (typeof response.message === "string" && response.message.trim()) {
    return response.message;
  }
  if (
    isRecord(response.error) &&
    typeof response.error.message === "string" &&
    response.error.message.trim()
  ) {
    return response.error.message;
  }
  return undefined;
}

function failQuery(error: { code?: string } | null, fallback: string): never {
  if (error?.code === "42501" || error?.code === "AUTH2") {
    throw new PricingServiceError(
      "Anda tidak memiliki izin untuk melakukan tindakan ini.",
      error.code,
    );
  }
  if (error) {
    const mapped = describeRpcError(error as PostgrestError);
    if (mapped) throw new PricingServiceError(mapped.message, error.code);
  }
  throw new PricingServiceError(fallback, error?.code);
}

function unwrap<T>(
  response: unknown,
  error: { code?: string } | null,
  fallback: string,
): T {
  if (error) failQuery(error, fallback);
  const result = unwrapRpcResult<T>(response);
  if (result.ok) return result.data;
  throw new PricingServiceError(
    serverMessage(response) ??
      (result.error.kind === "forbidden"
        ? result.error.message
        : fallback),
    responseCode(response),
  );
}

function text(value: unknown, field: string): string {
  if (typeof value === "string") return value;
  if (typeof value === "number" && Number.isFinite(value)) {
    if (Number.isInteger(value) && !Number.isSafeInteger(value)) {
      throw new PricingServiceError(
        `Nilai ${field} melebihi batas presisi aman untuk ditampilkan.`,
      );
    }
    return String(value);
  }
  throw new PricingServiceError(`Format ${field} dari server tidak valid.`);
}

function warningText(value: unknown): string | undefined {
  if (typeof value === "string") return value;
  if (typeof value !== "number" || !Number.isFinite(value)) return undefined;
  if (Number.isInteger(value) && !Number.isSafeInteger(value)) return undefined;
  return String(value);
}

function nullableText(value: unknown, field: string): string | null {
  return value == null ? null : text(value, field);
}

function parsePrice(value: unknown): ProductPrice {
  if (
    !isRecord(value) ||
    typeof value.id !== "string" ||
    typeof value.product_id !== "string" ||
    (value.price_type !== "NORMAL" && value.price_type !== "WHOLESALE") ||
    typeof value.unit_id !== "string" ||
    typeof value.is_active !== "boolean" ||
    typeof value.updated_at !== "string" ||
    typeof value.updated_by !== "string"
  ) {
    throw new PricingServiceError("Format data harga dari server tidak valid.");
  }
  return {
    id: value.id,
    product_id: value.product_id,
    price_type: value.price_type,
    unit_id: value.unit_id,
    min_quantity: nullableText(value.min_quantity, "jumlah minimum"),
    price: text(value.price, "harga"),
    is_active: value.is_active,
    updated_at: value.updated_at,
    updated_by: value.updated_by,
  };
}

function parseWarning(value: unknown): MarginLowWarning | PriceBelowCostWarning {
  if (!isRecord(value) || typeof value.code !== "string") {
    throw new PricingServiceError("Format peringatan harga dari server tidak valid.");
  }
  if (value.code === "MARGIN_LOW") {
    return {
      code: value.code,
      message:
        typeof value.message === "string"
          ? value.message
          : "Margin harga berada di bawah batas minimum.",
      margin_percent: text(value.margin_percent, "margin"),
      min_margin_percent: text(value.min_margin_percent, "batas margin"),
    };
  }
  if (value.code === "PRICE_BELOW_COST") {
    if (typeof value.price_id !== "string" || typeof value.unit_id !== "string") {
      throw new PricingServiceError("Format peringatan HPP dari server tidak valid.");
    }
    const priceType =
      value.price_type === "NORMAL" || value.price_type === "WHOLESALE"
        ? value.price_type
        : null;
    return {
      code: value.code,
      price_id: value.price_id,
      price_type: priceType,
      unit_id: value.unit_id,
      min_quantity:
        value.min_quantity == null
          ? null
          : warningText(value.min_quantity),
      ...(warningText(value.price) !== undefined
        ? { price: warningText(value.price) }
        : {}),
      ...(warningText(value.floor_price) !== undefined
        ? { floor_price: warningText(value.floor_price) }
        : {}),
      ...(typeof value.price_source === "string"
        ? { price_source: value.price_source }
        : {}),
      ...(typeof value.customer_id === "string"
        ? { customer_id: value.customer_id }
        : {}),
    };
  }
  throw new PricingServiceError("Kode peringatan harga dari server tidak dikenal.");
}

function parseWarnings(value: unknown): Array<MarginLowWarning | PriceBelowCostWarning> {
  if (value == null) return [];
  if (!Array.isArray(value)) {
    throw new PricingServiceError("Format peringatan harga dari server tidak valid.");
  }
  return value.map(parseWarning);
}

function parseCost(value: unknown): ProductCost {
  if (
    !isRecord(value) ||
    typeof value.product_id !== "string" ||
    typeof value.sku !== "string" ||
    typeof value.name !== "string"
  ) {
    throw new PricingServiceError("Format data HPP dari server tidak valid.");
  }
  return {
    product_id: value.product_id,
    reference_cost: nullableText(value.reference_cost, "HPP referensi"),
    updated_at: typeof value.updated_at === "string" ? value.updated_at : null,
    updated_by: typeof value.updated_by === "string" ? value.updated_by : null,
    sku: value.sku,
    name: value.name,
  };
}

function parseSettings(value: unknown): PricingSettings {
  if (
    !isRecord(value) ||
    typeof value.updated_at !== "string" ||
    (value.updated_by != null && typeof value.updated_by !== "string")
  ) {
    throw new PricingServiceError(
      "Format pengaturan batas margin dari server tidak valid.",
    );
  }
  return {
    min_margin_percent: nullableText(value.min_margin_percent, "batas margin"),
    updated_at: value.updated_at,
    updated_by:
      typeof value.updated_by === "string" ? value.updated_by : null,
  };
}

function parseHistory(value: unknown): PriceHistory {
  if (
    !isRecord(value) ||
    typeof value.id !== "string" ||
    typeof value.product_id !== "string" ||
    (value.price_type !== "NORMAL" && value.price_type !== "WHOLESALE") ||
    typeof value.unit_id !== "string" ||
    typeof value.reason !== "string" ||
    typeof value.changed_by !== "string" ||
    typeof value.changed_at !== "string"
  ) {
    throw new PricingServiceError("Format riwayat harga dari server tidak valid.");
  }
  return {
    id: value.id,
    product_id: value.product_id,
    price_type: value.price_type,
    unit_id: value.unit_id,
    min_quantity: nullableText(value.min_quantity, "jumlah minimum"),
    old_price: nullableText(value.old_price, "harga lama"),
    new_price: text(value.new_price, "harga baru"),
    reason: value.reason,
    changed_by: value.changed_by,
    changed_at: value.changed_at,
  };
}

function requiredReason(reason: string): string {
  const value = reason.trim();
  if (!value) throw new PricingServiceError("Alasan wajib diisi.", "MD02");
  return value;
}

export async function listProductPrices(
  productId: string,
): Promise<ProductPrice[]> {
  const { data, error } = await supabase
    .from("product_prices")
    .select(
      "id,product_id,price_type,unit_id,min_quantity:min_quantity::text,price:price::text,is_active,updated_at,updated_by",
    )
    .eq("product_id", productId)
    .order("price_type", { ascending: true })
    .order("unit_id", { ascending: true });
  if (error) failQuery(error, "Gagal memuat daftar harga.");
  if (!Array.isArray(data)) {
    throw new PricingServiceError("Format daftar harga dari server tidak valid.");
  }
  return data.map(parsePrice);
}

export async function getProductCost(productId: string): Promise<ProductCost> {
  const { data, error } = await supabase.rpc("master_cost_get", {
    p_product_id: productId,
  });
  return parseCost(unwrap(data, error, "Gagal memuat HPP referensi."));
}

export async function setProductCost(input: {
  productId: string;
  referenceCost: string;
  reason: string;
}): Promise<PriceBelowCostWarning[]> {
  const reason = requiredReason(input.reason);
  if (!/^\d+$/.test(input.referenceCost.trim())) {
    throw new PricingServiceError(
      "HPP referensi harus berupa Rupiah bulat nol atau lebih.",
      "MD02",
    );
  }
  const { data, error } = await supabase.rpc("master_cost_set", {
    p_product_id: input.productId,
    p_reference_cost: input.referenceCost.trim(),
    p_reason: reason,
  });
  const result = unwrap<unknown>(data, error, "Gagal menyimpan HPP referensi.");
  if (!isRecord(result)) {
    throw new PricingServiceError("Format hasil penyimpanan HPP tidak valid.");
  }
  return parseWarnings(result.warnings).filter(
    (warning): warning is PriceBelowCostWarning =>
      warning.code === "PRICE_BELOW_COST",
  );
}

export async function getPricingSettings(): Promise<PricingSettings> {
  const { data, error } = await supabase.rpc("master_pricing_settings_get");
  return parseSettings(
    unwrap(data, error, "Gagal memuat batas margin minimum."),
  );
}

export async function setMinimumMargin(input: {
  minMarginPercent: string | null;
  reason: string;
}): Promise<PricingSettings> {
  const reason = requiredReason(input.reason);
  if (
    input.minMarginPercent !== null &&
    (!/^\d+(?:\.\d{1,2})?$/.test(input.minMarginPercent.trim()) ||
      Number(input.minMarginPercent) > 100)
  ) {
    throw new PricingServiceError(
      "Batas margin harus kosong atau 0–100 dengan maksimal 2 desimal.",
      "MD02",
    );
  }
  const { data, error } = await supabase.rpc("master_pricing_margin_set", {
    p_min_margin_percent: input.minMarginPercent?.trim() ?? null,
    p_reason: reason,
  });
  return parseSettings(
    unwrap(data, error, "Gagal menyimpan batas margin minimum."),
  );
}

export async function setProductPrice(input: {
  productId: string;
  priceType: PriceType;
  unitId: string;
  minQuantity: string | null;
  price: string;
  reason: string;
}): Promise<MarginLowWarning[]> {
  const reason = requiredReason(input.reason);
  if (!/^\d+$/.test(input.price.trim()) || BigInt(input.price.trim()) <= 0n) {
    throw new PricingServiceError(
      "Harga harus berupa Rupiah bulat positif.",
      "MD02",
    );
  }
  if (input.priceType === "NORMAL" && input.minQuantity !== null) {
    throw new PricingServiceError(
      "Harga NORMAL tidak memakai jumlah minimum.",
      "MD02",
    );
  }
  if (
    input.priceType === "WHOLESALE" &&
    (!input.minQuantity ||
      !/^\d+(?:\.\d{1,3})?$/.test(input.minQuantity) ||
      Number(input.minQuantity) <= 0)
  ) {
    throw new PricingServiceError(
      "Harga grosir memerlukan jumlah minimum positif dengan maksimal 3 desimal.",
      "MD02",
    );
  }
  const { data, error } = await supabase.rpc("master_price_set", {
    p_product_id: input.productId,
    p_price_type: input.priceType,
    p_unit_id: input.unitId,
    p_min_quantity: input.minQuantity,
    p_price: input.price.trim(),
    p_reason: reason,
  });
  const result = unwrap<unknown>(data, error, "Gagal menyimpan harga.");
  if (!isRecord(result)) {
    throw new PricingServiceError("Format hasil penyimpanan harga tidak valid.");
  }
  return parseWarnings(result.warnings).filter(
    (warning): warning is MarginLowWarning => warning.code === "MARGIN_LOW",
  );
}

export async function deactivateProductPrice(
  priceId: string,
  reasonInput: string,
): Promise<void> {
  const reason = requiredReason(reasonInput);
  const { data, error } = await supabase.rpc("master_price_deactivate", {
    p_price_id: priceId,
    p_reason: reason,
  });
  unwrap(data, error, "Gagal menonaktifkan harga.");
}

export async function listPriceHistory(input: {
  productId: string;
  cursor: Pick<PriceHistory, "changed_at" | "id"> | null;
}): Promise<PriceHistoryPage> {
  let query = supabase
    .from("price_histories")
    .select(
      "id,product_id,price_type,unit_id,min_quantity:min_quantity::text,old_price:old_price::text,new_price:new_price::text,reason,changed_by,changed_at",
    )
    .eq("product_id", input.productId);
  if (input.cursor) {
    query = query.or(
      `changed_at.lt.${input.cursor.changed_at},and(changed_at.eq.${input.cursor.changed_at},id.lt.${input.cursor.id})`,
    );
  }
  const { data, error } = await query
    .order("changed_at", { ascending: false })
    .order("id", { ascending: false })
    .limit(HISTORY_PAGE_SIZE + 1);
  if (error) failQuery(error, "Gagal memuat riwayat harga.");
  if (!Array.isArray(data)) {
    throw new PricingServiceError(
      "Format riwayat harga dari server tidak valid.",
    );
  }
  const parsed = data.map(parseHistory);
  return {
    items: parsed.slice(0, HISTORY_PAGE_SIZE),
    hasMore: parsed.length > HISTORY_PAGE_SIZE,
  };
}

export async function getProfileNames(
  userIds: string[],
): Promise<Map<string, string>> {
  const uniqueIds = Array.from(new Set(userIds));
  if (!uniqueIds.length) return new Map();
  const { data, error } = await supabase
    .from("profiles")
    .select("user_id,full_name")
    .in("user_id", uniqueIds);
  if (error) failQuery(error, "Gagal memuat nama pengguna.");
  const names = new Map<string, string>();
  for (const profile of data ?? []) {
    if (
      isRecord(profile) &&
      typeof profile.user_id === "string" &&
      typeof profile.full_name === "string"
    ) {
      names.set(profile.user_id, profile.full_name);
    }
  }
  return names;
}
