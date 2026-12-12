import type { PostgrestError } from "@supabase/supabase-js";
import { supabase } from "../lib/supabase";
import { describeRpcError, unwrapRpcResult } from "../utils/supabaseErrors";

export interface Supplier {
  id: string;
  name: string;
  contact_person: string | null;
  phone: string | null;
  address: string | null;
  notes: string | null;
  is_active: boolean;
}

export type SupplierStatus = "ACTIVE" | "INACTIVE" | "ALL";

export interface SupplierPage {
  items: Supplier[];
  total: number;
  limit: number;
  offset: number;
}

export class SupplierServiceError extends Error {
  readonly code?: string;

  constructor(message: string, code?: string) {
    super(message);
    this.name = "SupplierServiceError";
    this.code = code;
  }
}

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

function unwrap<T>(
  response: unknown,
  error: PostgrestError | null,
  fallback: string,
): T {
  if (error) {
    const mapped = describeRpcError(error);
    throw new SupplierServiceError(
      mapped?.message ?? fallback,
      error.code,
    );
  }
  const result = unwrapRpcResult<T>(response);
  if (result.ok) return result.data;
  throw new SupplierServiceError(
    result.error.message || fallback,
    responseCode(response),
  );
}

function requiredString(
  value: unknown,
  field: string,
): string {
  if (typeof value !== "string") {
    throw new SupplierServiceError(`Format ${field} dari server tidak valid.`);
  }
  return value;
}

function optionalString(value: unknown, field: string): string | null {
  if (value == null) return null;
  return requiredString(value, field);
}

function parseSupplier(value: unknown): Supplier {
  if (
    !isRecord(value) ||
    typeof value.is_active !== "boolean"
  ) {
    throw new SupplierServiceError("Format data supplier dari server tidak valid.");
  }
  return {
    id: requiredString(value.id, "ID supplier"),
    name: requiredString(value.name, "nama supplier"),
    contact_person: optionalString(value.contact_person, "kontak supplier"),
    phone: optionalString(value.phone, "telepon supplier"),
    address: optionalString(value.address, "alamat supplier"),
    notes: optionalString(value.notes, "catatan supplier"),
    is_active: value.is_active,
  };
}

function safeCount(value: unknown, field: string): number {
  if (
    typeof value !== "number" ||
    !Number.isSafeInteger(value) ||
    value < 0
  ) {
    throw new SupplierServiceError(`Format ${field} dari server tidak valid.`);
  }
  return value;
}

function parsePage(value: unknown): SupplierPage {
  if (!isRecord(value) || !Array.isArray(value.items)) {
    throw new SupplierServiceError("Format daftar supplier dari server tidak valid.");
  }
  return {
    items: value.items.map(parseSupplier),
    total: safeCount(value.total, "jumlah supplier"),
    limit: safeCount(value.limit, "batas halaman"),
    offset: safeCount(value.offset, "offset halaman"),
  };
}

export async function listSuppliers(input: {
  search: string;
  status: SupplierStatus;
  limit: number;
  offset: number;
}): Promise<SupplierPage> {
  const { data, error } = await supabase.rpc("master_supplier_list", {
    p_search: input.search || null,
    p_status: input.status,
    p_limit: input.limit,
    p_offset: input.offset,
  });
  return parsePage(
    unwrap(data, error, "Gagal memuat daftar supplier."),
  );
}

export async function getSupplier(supplierId: string): Promise<Supplier> {
  const { data, error } = await supabase.rpc("master_supplier_get", {
    p_id: supplierId,
  });
  return parseSupplier(unwrap(data, error, "Gagal memuat supplier."));
}

export async function upsertSupplier(input: {
  id?: string;
  name: string;
  contactPerson: string;
  phone: string;
  address: string;
  notes: string;
  isActive: boolean;
}): Promise<Supplier> {
  const { data, error } = await supabase.rpc("master_supplier_upsert", {
    p_name: input.name.trim(),
    p_contact_person: input.contactPerson,
    p_phone: input.phone,
    p_address: input.address,
    p_notes: input.notes,
    p_is_active: input.isActive,
    p_id: input.id ?? null,
  });
  return parseSupplier(unwrap(data, error, "Gagal menyimpan supplier."));
}
