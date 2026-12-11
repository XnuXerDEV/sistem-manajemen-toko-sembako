import type { PostgrestError } from "@supabase/supabase-js";
import { supabase } from "../lib/supabase";
import {
  describeRpcError,
  unwrapRpcResult,
} from "../utils/supabaseErrors";
import type { MarginLowWarning } from "./pricingService";

export interface CustomerPriceRule {
  rule_id: string;
  customer_id: string;
  product_id: string;
  product_name: string;
  sku: string;
  unit_id: string;
  unit_code: string;
  price: string;
  is_active: boolean;
  updated_at: string;
}

export interface CustomerPriceHistory {
  id: string;
  customer_id: string;
  product_id: string;
  product_name: string;
  sku: string;
  unit_id: string;
  unit_code: string;
  old_price: string | null;
  new_price: string;
  reason: string;
  changed_by: string;
  changed_at: string;
}

export interface CustomerPriceHistoryPage {
  items: CustomerPriceHistory[];
  hasMore: boolean;
}

export interface ProductCustomerPrice {
  rule_id: string;
  customer_id: string;
  customer_name: string;
  customer_category: "UMUM" | "LANGGANAN" | "GROSIR";
  product_id: string;
  unit_id: string;
  unit_code: string;
  price: string;
  is_active: boolean;
  updated_at: string;
}

export class CustomerPriceServiceError extends Error {
  readonly code?: string;

  constructor(message: string, code?: string) {
    super(message);
    this.name = "CustomerPriceServiceError";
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
  return isRecord(response.error) && typeof response.error.code === "string"
    ? response.error.code
    : undefined;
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
    throw new CustomerPriceServiceError(
      "Anda tidak memiliki izin untuk melakukan tindakan ini.",
      error.code,
    );
  }
  if (error) {
    const mapped = describeRpcError(error as PostgrestError);
    if (mapped) {
      throw new CustomerPriceServiceError(mapped.message, error.code);
    }
  }
  throw new CustomerPriceServiceError(fallback, error?.code);
}

function unwrap<T>(
  response: unknown,
  error: { code?: string } | null,
  fallback: string,
): T {
  if (error) failQuery(error, fallback);
  const result = unwrapRpcResult<T>(response);
  if (result.ok) return result.data;
  if (result.error.kind === "forbidden") {
    throw new CustomerPriceServiceError(
      result.error.message,
      responseCode(response),
    );
  }
  throw new CustomerPriceServiceError(
    serverMessage(response) ?? fallback,
    responseCode(response),
  );
}

function text(value: unknown, field: string): string {
  if (typeof value === "string") return value;
  if (
    typeof value === "number" &&
    Number.isSafeInteger(value) &&
    Number.isFinite(value)
  ) {
    return String(value);
  }
  throw new CustomerPriceServiceError(
    `Format ${field} dari server tidak valid atau melebihi presisi aman.`,
  );
}

function requiredString(value: unknown, field: string): string {
  if (typeof value !== "string") {
    throw new CustomerPriceServiceError(`Format ${field} dari server tidak valid.`);
  }
  return value;
}

function object(value: unknown): Record<string, unknown> | null {
  if (isRecord(value)) return value;
  if (Array.isArray(value) && isRecord(value[0])) return value[0];
  return null;
}

function category(
  value: unknown,
): ProductCustomerPrice["customer_category"] {
  if (value === "UMUM" || value === "LANGGANAN" || value === "GROSIR") {
    return value;
  }
  throw new CustomerPriceServiceError(
    "Format kategori pelanggan dari server tidak valid.",
  );
}

function parseCustomerPriceRule(value: unknown): CustomerPriceRule {
  if (
    !isRecord(value) ||
    typeof value.is_active !== "boolean" ||
    typeof value.updated_at !== "string"
  ) {
    throw new CustomerPriceServiceError(
      "Format daftar harga khusus pelanggan dari server tidak valid.",
    );
  }
  return {
    rule_id: requiredString(value.rule_id, "ID aturan harga"),
    customer_id: requiredString(value.customer_id, "ID pelanggan"),
    product_id: requiredString(value.product_id, "ID produk"),
    product_name: requiredString(value.product_name, "nama produk"),
    sku: requiredString(value.sku, "SKU"),
    unit_id: requiredString(value.unit_id, "ID satuan"),
    unit_code: requiredString(value.unit_code, "kode satuan"),
    price: text(value.price, "harga"),
    is_active: value.is_active,
    updated_at: value.updated_at,
  };
}

function parseHistory(value: unknown): CustomerPriceHistory {
  if (
    !isRecord(value) ||
    typeof value.changed_at !== "string" ||
    typeof value.reason !== "string"
  ) {
    throw new CustomerPriceServiceError(
      "Format riwayat harga khusus pelanggan dari server tidak valid.",
    );
  }
  const product = object(value.product);
  const unit = object(value.unit);
  return {
    id: requiredString(value.id, "ID riwayat"),
    customer_id: requiredString(value.customer_id, "ID pelanggan"),
    product_id: requiredString(value.product_id, "ID produk"),
    product_name: requiredString(product?.name, "nama produk riwayat"),
    sku: requiredString(product?.sku, "SKU riwayat"),
    unit_id: requiredString(value.unit_id, "ID satuan"),
    unit_code: requiredString(unit?.code, "kode satuan riwayat"),
    old_price: value.old_price == null ? null : text(value.old_price, "harga lama"),
    new_price: text(value.new_price, "harga baru"),
    reason: value.reason,
    changed_by: requiredString(value.changed_by, "ID pengubah"),
    changed_at: value.changed_at,
  };
}

function parseProductCustomerPrice(value: unknown): ProductCustomerPrice {
  if (
    !isRecord(value) ||
    typeof value.is_active !== "boolean" ||
    typeof value.updated_at !== "string"
  ) {
    throw new CustomerPriceServiceError(
      "Format daftar harga produk dari server tidak valid.",
    );
  }
  const customer = object(value.customer);
  const unit = object(value.unit);
  return {
    rule_id: requiredString(value.id, "ID aturan harga"),
    customer_id: requiredString(value.customer_id, "ID pelanggan"),
    customer_name: requiredString(customer?.name, "nama pelanggan"),
    customer_category: category(customer?.category),
    product_id: requiredString(value.product_id, "ID produk"),
    unit_id: requiredString(value.unit_id, "ID satuan"),
    unit_code: requiredString(unit?.code, "kode satuan"),
    price: text(value.price, "harga"),
    is_active: value.is_active,
    updated_at: value.updated_at,
  };
}

function requiredReason(reason: string): string {
  const value = reason.trim();
  if (!value) {
    throw new CustomerPriceServiceError("Alasan wajib diisi.", "MD02");
  }
  return value;
}

function parseMarginWarning(value: unknown): MarginLowWarning {
  if (!isRecord(value) || value.code !== "MARGIN_LOW") {
    throw new CustomerPriceServiceError(
      "Format peringatan margin dari server tidak valid.",
    );
  }
  return {
    code: "MARGIN_LOW",
    message:
      typeof value.message === "string"
        ? value.message
        : "Margin harga berada di bawah batas minimum.",
    margin_percent: text(value.margin_percent, "margin"),
    min_margin_percent: text(value.min_margin_percent, "batas margin"),
  };
}

export async function listCustomerPrices(
  customerId: string,
  includeInactive = false,
): Promise<CustomerPriceRule[]> {
  const { data, error } = await supabase.rpc("master_customer_price_list", {
    p_customer_id: customerId,
    p_include_inactive: includeInactive,
  });
  const result = unwrap<unknown>(
    data,
    error,
    "Gagal memuat harga khusus pelanggan.",
  );
  if (!isRecord(result) || !Array.isArray(result.items)) {
    throw new CustomerPriceServiceError(
      "Format daftar harga khusus pelanggan dari server tidak valid.",
    );
  }
  return result.items.map(parseCustomerPriceRule);
}

export async function listCustomerPriceHistory(input: {
  customerId: string;
  cursor: Pick<CustomerPriceHistory, "changed_at" | "id"> | null;
}): Promise<CustomerPriceHistoryPage> {
  let query = supabase
    .from("customer_price_histories")
    .select(
      "id,customer_id,product_id,unit_id,old_price:old_price::text,new_price:new_price::text,reason,changed_by,changed_at,product:products(name,sku),unit:units(code)",
    )
    .eq("customer_id", input.customerId);
  if (input.cursor) {
    query = query.or(
      `changed_at.lt.${input.cursor.changed_at},and(changed_at.eq.${input.cursor.changed_at},id.lt.${input.cursor.id})`,
    );
  }
  const { data, error } = await query
    .order("changed_at", { ascending: false })
    .order("id", { ascending: false })
    .limit(HISTORY_PAGE_SIZE + 1);
  if (error) failQuery(error, "Gagal memuat riwayat harga khusus.");
  if (!Array.isArray(data)) {
    throw new CustomerPriceServiceError(
      "Format riwayat harga khusus pelanggan dari server tidak valid.",
    );
  }
  const parsed = data.map(parseHistory);
  return {
    items: parsed.slice(0, HISTORY_PAGE_SIZE),
    hasMore: parsed.length > HISTORY_PAGE_SIZE,
  };
}

export async function listProductCustomerPrices(
  productId: string,
  includeInactive = false,
): Promise<ProductCustomerPrice[]> {
  let query = supabase
    .from("customer_price_rules")
    .select(
      "id,customer_id,product_id,unit_id,price:price::text,is_active,updated_at,customer:customers!inner(name,category),unit:units!inner(code)",
    )
    .eq("product_id", productId);
  if (!includeInactive) query = query.eq("is_active", true);
  const { data, error } = await query
    .order("customer_id", { ascending: true })
    .order("unit_id", { ascending: true });
  if (error) failQuery(error, "Gagal memuat harga khusus produk.");
  if (!Array.isArray(data)) {
    throw new CustomerPriceServiceError(
      "Format daftar harga khusus produk dari server tidak valid.",
    );
  }
  return data.map(parseProductCustomerPrice);
}

export async function setCustomerPrice(input: {
  customerId: string;
  productId: string;
  unitId: string;
  price: string;
  reason: string;
}): Promise<MarginLowWarning[]> {
  const reason = requiredReason(input.reason);
  const price = input.price.trim();
  if (!/^\d+$/.test(price) || BigInt(price) <= 0n) {
    throw new CustomerPriceServiceError(
      "Harga harus berupa Rupiah bulat positif.",
      "MD02",
    );
  }
  const { data, error } = await supabase.rpc("master_customer_price_set", {
    p_customer_id: input.customerId,
    p_product_id: input.productId,
    p_unit_id: input.unitId,
    p_price: price,
    p_reason: reason,
  });
  const result = unwrap<unknown>(
    data,
    error,
    "Gagal menyimpan harga khusus pelanggan.",
  );
  if (!isRecord(result)) {
    throw new CustomerPriceServiceError(
      "Format hasil penyimpanan harga khusus dari server tidak valid.",
    );
  }
  if (result.warnings == null) return [];
  if (!Array.isArray(result.warnings)) {
    throw new CustomerPriceServiceError(
      "Format peringatan harga khusus dari server tidak valid.",
    );
  }
  return result.warnings.map(parseMarginWarning);
}

export async function deactivateCustomerPrice(
  ruleId: string,
  reasonInput: string,
): Promise<void> {
  const reason = requiredReason(reasonInput);
  const { data, error } = await supabase.rpc(
    "master_customer_price_deactivate",
    {
      p_rule_id: ruleId,
      p_reason: reason,
    },
  );
  unwrap(data, error, "Gagal menonaktifkan harga khusus pelanggan.");
}
