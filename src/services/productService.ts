import { supabase } from "../lib/supabase";
import { describeRpcError, unwrapRpcResult } from "../utils/supabaseErrors";

export interface Product {
  id: string;
  sku: string;
  name: string;
  category_id: string;
  base_unit_id: string;
  purchase_unit_id: string;
  sale_unit_id: string;
  min_stock: string | number;
  is_active: boolean;
}

export interface ProductAlias {
  id: string;
  product_id: string;
  alias: string;
}

export interface ProductConversion {
  id: string;
  product_id: string;
  unit_id: string;
  factor_to_base: string | number;
}

export interface Category {
  id: string;
  parent_id: string | null;
  name: string;
  is_active: boolean;
}

export interface Unit {
  id: string;
  code: string;
  name: string;
  allow_fraction: boolean;
  is_active: boolean;
}

export interface ProductListItem extends Product {
  normal_price: string | null;
}

export interface ProductPage {
  items: ProductListItem[];
  hasMore: boolean;
}

export type ProductListStatus = "ACTIVE" | "INACTIVE" | "ALL";

export interface ProductMasterItem extends Product {
  normal_price: string | null;
  reference_cost: string | null;
  price_below_cost: boolean;
}

export interface ProductMasterPage {
  items: ProductMasterItem[];
  total: number;
  limit: number;
  offset: number;
}

export class ProductServiceError extends Error {
  readonly code?: string;

  constructor(message: string, code?: string) {
    super(message);
    this.name = "ProductServiceError";
    this.code = code;
  }
}

const PRODUCT_COLUMNS =
  "id,sku,name,category_id,base_unit_id,purchase_unit_id,sale_unit_id,min_stock,is_active";
const PAGE_SIZE = 50;

function isProduct(value: unknown): value is Product {
  if (typeof value !== "object" || value === null) return false;
  const product = value as Record<string, unknown>;
  return (
    typeof product.id === "string" &&
    typeof product.sku === "string" &&
    typeof product.name === "string" &&
    typeof product.category_id === "string" &&
    typeof product.base_unit_id === "string" &&
    typeof product.purchase_unit_id === "string" &&
    typeof product.sale_unit_id === "string" &&
    (typeof product.min_stock === "number" ||
      typeof product.min_stock === "string") &&
    typeof product.is_active === "boolean"
  );
}

function parseProducts(rows: unknown): Product[] {
  if (!Array.isArray(rows) || !rows.every(isProduct)) {
    throw new ProductServiceError("Format data produk dari server tidak valid.");
  }
  return rows;
}

function getResponseCode(response: unknown): string | undefined {
  if (typeof response !== "object" || response === null) return undefined;
  const envelope = response as Record<string, unknown>;
  if (typeof envelope.code === "string") return envelope.code;
  if (typeof envelope.error !== "object" || envelope.error === null) {
    return undefined;
  }
  const error = envelope.error as Record<string, unknown>;
  return typeof error.code === "string" ? error.code : undefined;
}

function failQuery(error: { code?: string } | null, fallback: string): never {
  const code = error?.code;
  if (code === "42501" || code === "AUTH2") {
    throw new ProductServiceError(
      "Anda tidak memiliki izin untuk melakukan tindakan ini.",
      code,
    );
  }
  throw new ProductServiceError(fallback, code);
}

function unwrap<T>(
  response: unknown,
  error: { code?: string; message?: string } | null,
  fallback: string,
): T {
  if (error) {
    const mapped = describeRpcError(error as never);
    if (mapped) throw new ProductServiceError(mapped.message, error.code);
    failQuery(error, fallback);
  }

  const result = unwrapRpcResult<T>(response);
  if (result.ok) return result.data;

  const code = getResponseCode(response);
  if (code === "MD01" || code === "MD02" || code === "MD03") {
    throw new ProductServiceError(result.error.message, code);
  }
  throw new ProductServiceError(
    result.error.kind === "forbidden"
      ? result.error.message
      : fallback,
    code,
  );
}

function requireReason(reason: string): string {
  const value = reason.trim();
  if (!value) {
    throw new ProductServiceError("Alasan wajib diisi.", "MD02");
  }
  return value;
}

function normalizeFactor(factor: string): string {
  const value = factor.trim();
  if (!/^\d+(?:\.\d{1,8})?$/.test(value)) {
    throw new ProductServiceError(
      "Faktor harus positif dengan maksimal 8 angka desimal.",
      "MD02",
    );
  }

  const [wholePart, fraction = ""] = value.split(".");
  const whole = wholePart.replace(/^0+(?=\d)/, "");
  const scaled = BigInt(`${whole}${fraction.padEnd(8, "0")}`);
  const maximum = 99999999999999999999n;
  if (scaled <= 0n || scaled > maximum) {
    throw new ProductServiceError(
      "Faktor harus positif dengan maksimal 8 angka desimal.",
      "MD02",
    );
  }
  return `${whole}${fraction ? `.${fraction}` : ""}`;
}

function makeProductQuery(
  columns: string,
  categoryId: string | null,
  isActive: boolean | null,
  cursor: string | null,
  limit: number,
) {
  let filtered = supabase.from("products").select(columns);
  if (categoryId) filtered = filtered.eq("category_id", categoryId);
  if (isActive !== null) filtered = filtered.eq("is_active", isActive);
  if (cursor) filtered = filtered.gt("sku", cursor);
  return filtered.order("sku", { ascending: true }).limit(limit + 1);
}

function sortProducts(rows: Product[]): Product[] {
  return rows.sort((a, b) => (a.sku < b.sku ? -1 : a.sku > b.sku ? 1 : 0));
}

async function loadProducts(
  search: string,
  categoryId: string | null,
  isActive: boolean | null,
  cursor: string | null,
  limit: number,
): Promise<Product[]> {
  const query = (columns = PRODUCT_COLUMNS) =>
    makeProductQuery(
      columns,
      categoryId,
      isActive,
      cursor,
      limit,
    );

  if (!search) {
    const { data, error } = await query();
    if (error) failQuery(error, "Gagal memuat daftar produk.");
    return parseProducts(data);
  }

  const pattern = `%${search}%`;
  const [byName, bySku, byAlias] = await Promise.all([
    query().ilike("name", pattern),
    query().ilike("sku", pattern),
    query(`${PRODUCT_COLUMNS},product_aliases!inner(alias_normalized)`)
      .ilike("product_aliases.alias_normalized", pattern)
      .eq("product_aliases.is_active", true),
  ]);

  for (const result of [byName, bySku, byAlias]) {
    if (result.error) failQuery(result.error, "Gagal mencari produk.");
  }

  const unique = new Map<string, Product>();
  for (const row of [
    ...parseProducts(byName.data),
    ...parseProducts(bySku.data),
    ...parseProducts(byAlias.data),
  ]) {
    unique.set(row.id, row);
  }
  return sortProducts(Array.from(unique.values()));
}

export async function listProducts(options: {
  search: string;
  categoryId: string | null;
  isActive: boolean | null;
  cursor: string | null;
  limit?: number;
}): Promise<ProductPage> {
  const limit = options.limit ?? PAGE_SIZE;
  const rows = await loadProducts(
    options.search.trim(),
    options.categoryId,
    options.isActive,
    options.cursor,
    limit,
  );
  const items = rows.slice(0, limit);
  const hasMore = rows.length > limit;
  if (items.length === 0) return { items: [], hasMore: false };

  const { data: prices, error } = await supabase
    .from("product_prices")
    .select("product_id,unit_id,price")
    .in(
      "product_id",
      items.map((item) => item.id),
    )
    .eq("price_type", "NORMAL")
    .eq("is_active", true);
  if (error) failQuery(error, "Gagal memuat harga normal produk.");

  const normalPrices = new Map<string, string>();
  for (const price of (prices ?? []) as Array<{
    product_id: string;
    unit_id: string;
    price: number | string;
  }>) {
    normalPrices.set(`${price.product_id}:${price.unit_id}`, String(price.price));
  }

  return {
    items: items.map((item) => ({
      ...item,
      normal_price:
        normalPrices.get(`${item.id}:${item.sale_unit_id}`) ?? null,
    })),
    hasMore,
  };
}

function moneyText(value: unknown, field: string): string | null {
  if (value === null || value === undefined) return null;
  if (typeof value !== "number" && typeof value !== "string") {
    throw new ProductServiceError(`Format ${field} dari server tidak valid.`);
  }
  const text = String(value);
  if (!/^\d+$/.test(text)) {
    throw new ProductServiceError(`Format ${field} dari server tidak valid.`);
  }
  return text;
}

function safeCount(value: unknown, field: string): number {
  if (
    typeof value !== "number" ||
    !Number.isSafeInteger(value) ||
    value < 0
  ) {
    throw new ProductServiceError(`Format ${field} dari server tidak valid.`);
  }
  return value;
}

function parseMasterItem(value: unknown): ProductMasterItem {
  if (!isProduct(value)) {
    throw new ProductServiceError("Format data produk dari server tidak valid.");
  }
  const record = value as unknown as Record<string, unknown>;
  if (typeof record.price_below_cost !== "boolean") {
    throw new ProductServiceError("Format data produk dari server tidak valid.");
  }
  return {
    ...value,
    normal_price: moneyText(record.normal_price, "harga normal produk"),
    reference_cost: moneyText(record.reference_cost, "HPP referensi"),
    price_below_cost: record.price_below_cost,
  };
}

function parseMasterPage(value: unknown): ProductMasterPage {
  if (!isRecord(value) || !Array.isArray(value.items)) {
    throw new ProductServiceError("Format daftar produk dari server tidak valid.");
  }
  return {
    items: value.items.map(parseMasterItem),
    total: safeCount(value.total, "jumlah produk"),
    limit: safeCount(value.limit, "batas halaman"),
    offset: safeCount(value.offset, "offset halaman"),
  };
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

export async function listProductMaster(options: {
  search: string;
  categoryId: string | null;
  status: ProductListStatus;
  limit?: number;
  offset?: number;
}): Promise<ProductMasterPage> {
  const { data, error } = await supabase.rpc("master_product_list", {
    p_search: options.search.trim() || null,
    p_category_id: options.categoryId,
    p_status: options.status,
    p_limit: options.limit ?? PAGE_SIZE,
    p_offset: options.offset ?? 0,
  });
  return parseMasterPage(
    unwrap(data, error, "Gagal memuat daftar produk."),
  );
}

export async function getProductLookups(): Promise<{
  categories: Category[];
  units: Unit[];
}> {
  const [categoryResult, unitResult] = await Promise.all([
    supabase
      .from("categories")
      .select("id,parent_id,name,is_active")
      .order("name"),
    supabase
      .from("units")
      .select("id,code,name,allow_fraction,is_active")
      .order("name"),
  ]);
  if (categoryResult.error) {
    failQuery(categoryResult.error, "Gagal memuat kategori.");
  }
  if (unitResult.error) failQuery(unitResult.error, "Gagal memuat satuan.");

  return {
    categories: (categoryResult.data ?? []) as Category[],
    units: (unitResult.data ?? []) as Unit[],
  };
}

export async function getProduct(productId: string): Promise<Product> {
  const { data, error } = await supabase
    .from("products")
    .select(PRODUCT_COLUMNS)
    .eq("id", productId)
    .maybeSingle();
  if (error) failQuery(error, "Gagal memuat produk.");
  if (!data) throw new ProductServiceError("Produk tidak ditemukan.", "MD03");
  if (!isProduct(data)) {
    throw new ProductServiceError("Format data produk dari server tidak valid.");
  }
  return data;
}

export async function getProductAliases(
  productId: string,
): Promise<ProductAlias[]> {
  const { data, error } = await supabase
    .from("product_aliases")
    .select("id,product_id,alias")
    .eq("product_id", productId)
    .order("alias");
  if (error) failQuery(error, "Gagal memuat alias produk.");
  return (data ?? []) as ProductAlias[];
}

export async function getProductConversions(
  productId: string,
): Promise<ProductConversion[]> {
  const { data, error } = await supabase
    .from("product_unit_conversions")
    .select("id,product_id,unit_id,factor_to_base")
    .eq("product_id", productId);
  if (error) failQuery(error, "Gagal memuat konversi satuan.");
  return (data ?? []) as ProductConversion[];
}

export async function createProduct(input: {
  name: string;
  categoryId: string;
  baseUnitId: string;
  purchaseUnitId: string;
  saleUnitId: string;
  minStock: string;
}): Promise<Product> {
  const { data, error } = await supabase.rpc("master_product_create", {
    p_name: input.name.trim(),
    p_category_id: input.categoryId,
    p_base_unit_id: input.baseUnitId,
    p_purchase_unit_id: input.purchaseUnitId,
    p_sale_unit_id: input.saleUnitId,
    p_min_stock: input.minStock,
    p_photo_path: null,
  });
  return unwrap(data, error, "Gagal menambahkan produk.");
}

export async function updateProduct(
  productId: string,
  input: {
    name: string;
    categoryId: string;
    baseUnitId: string;
    purchaseUnitId: string;
    saleUnitId: string;
    minStock: string;
    isActive: boolean;
  },
): Promise<Product> {
  const { data, error } = await supabase.rpc("master_product_update", {
    p_id: productId,
    p_name: input.name.trim(),
    p_category_id: input.categoryId,
    p_base_unit_id: input.baseUnitId,
    p_purchase_unit_id: input.purchaseUnitId,
    p_sale_unit_id: input.saleUnitId,
    p_min_stock: input.minStock,
    p_photo_path: null,
    p_is_active: input.isActive,
  });
  return unwrap(data, error, "Gagal menyimpan perubahan produk.");
}

export async function setProductActive(
  productId: string,
  isActive: boolean,
): Promise<Product> {
  const { data, error } = await supabase.rpc("master_product_set_active", {
    p_id: productId,
    p_is_active: isActive,
  });
  return unwrap(data, error, "Gagal mengubah status produk.");
}

export async function addProductAlias(
  productId: string,
  alias: string,
): Promise<ProductAlias> {
  const { data, error } = await supabase.rpc("master_alias_add", {
    p_product_id: productId,
    p_alias: alias.trim(),
  });
  return unwrap(data, error, "Gagal menambahkan alias.");
}

export async function removeProductAlias(
  aliasId: string,
): Promise<{ id: string; removed: boolean }> {
  const { data, error } = await supabase.rpc("master_alias_remove", {
    p_id: aliasId,
  });
  return unwrap(data, error, "Gagal menghapus alias.");
}

export async function upsertCategory(input: {
  id?: string;
  name: string;
  parentId: string | null;
  isActive: boolean;
}): Promise<Category> {
  const { data, error } = await supabase.rpc("master_category_upsert", {
    p_name: input.name.trim(),
    p_parent_id: input.parentId,
    p_is_active: input.isActive,
    p_id: input.id ?? null,
  });
  return unwrap(data, error, "Gagal menyimpan kategori.");
}

export async function upsertUnit(input: {
  id?: string;
  code: string;
  name: string;
  allowFraction: boolean;
  isActive: boolean;
}): Promise<Unit> {
  const { data, error } = await supabase.rpc("master_unit_upsert", {
    p_code: input.code.trim(),
    p_name: input.name.trim(),
    p_allow_fraction: input.allowFraction,
    p_is_active: input.isActive,
    p_id: input.id ?? null,
  });
  return unwrap(data, error, "Gagal menyimpan satuan.");
}

export async function setProductConversion(input: {
  productId: string;
  unitId: string;
  factorToBase: string;
  reason: string;
}): Promise<ProductConversion> {
  const reason = requireReason(input.reason);
  const factor = normalizeFactor(input.factorToBase);
  const { data, error } = await supabase.rpc("master_conversion_set", {
    p_product_id: input.productId,
    p_unit_id: input.unitId,
    p_factor_to_base: factor,
    p_reason: reason,
  });
  return unwrap(data, error, "Gagal menyimpan konversi satuan.");
}

export async function removeProductConversion(input: {
  productId: string;
  unitId: string;
  reason: string;
}): Promise<{ id: string; removed: boolean }> {
  const reason = requireReason(input.reason);
  const { data, error } = await supabase.rpc("master_conversion_remove", {
    p_product_id: input.productId,
    p_unit_id: input.unitId,
    p_reason: reason,
  });
  return unwrap(data, error, "Gagal menghapus konversi satuan.");
}
