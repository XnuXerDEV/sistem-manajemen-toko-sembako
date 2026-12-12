import type { PostgrestError } from "@supabase/supabase-js";
import { supabase } from "../lib/supabase";
import { describeRpcError, unwrapRpcResult } from "../utils/supabaseErrors";

export type CustomerCategory = "UMUM" | "LANGGANAN" | "GROSIR";

export interface Customer {
  id: string;
  name: string;
  phone: string;
  address: string | null;
  category: CustomerCategory;
  is_active: boolean;
}

export interface CustomerNote {
  note: string;
  created_at: string;
  created_by: string;
}

export interface CustomerDetail extends Customer {
  notes: CustomerNote[];
}

export type CustomerStatus = "ACTIVE" | "INACTIVE" | "ALL";

export interface CustomerPage {
  items: Customer[];
  total: number;
  limit: number;
  offset: number;
}

export class CustomerServiceError extends Error {
  readonly code?: string;

  constructor(message: string, code?: string) {
    super(message);
    this.name = "CustomerServiceError";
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
    throw new CustomerServiceError(
      mapped?.message ?? fallback,
      error.code,
    );
  }
  const result = unwrapRpcResult<T>(response);
  if (result.ok) return result.data;
  throw new CustomerServiceError(
    result.error.message || fallback,
    responseCode(response),
  );
}

function requiredString(value: unknown, field: string): string {
  if (typeof value !== "string") {
    throw new CustomerServiceError(`Format ${field} dari server tidak valid.`);
  }
  return value;
}

function safeCount(value: unknown, field: string): number {
  if (
    typeof value !== "number" ||
    !Number.isSafeInteger(value) ||
    value < 0
  ) {
    throw new CustomerServiceError(`Format ${field} dari server tidak valid.`);
  }
  return value;
}

function isCategory(value: unknown): value is CustomerCategory {
  return value === "UMUM" || value === "LANGGANAN" || value === "GROSIR";
}

function parseCustomer(value: unknown): Customer {
  if (
    !isRecord(value) ||
    typeof value.is_active !== "boolean" ||
    !isCategory(value.category)
  ) {
    throw new CustomerServiceError("Format data pelanggan dari server tidak valid.");
  }
  const address = value.address;
  if (address != null && typeof address !== "string") {
    throw new CustomerServiceError("Format alamat pelanggan dari server tidak valid.");
  }
  return {
    id: requiredString(value.id, "ID pelanggan"),
    name: requiredString(value.name, "nama pelanggan"),
    phone: requiredString(value.phone, "telepon pelanggan"),
    address: address ?? null,
    category: value.category,
    is_active: value.is_active,
  };
}

function parseNote(value: unknown): CustomerNote {
  if (!isRecord(value)) {
    throw new CustomerServiceError("Format catatan pelanggan dari server tidak valid.");
  }
  return {
    note: requiredString(value.note, "catatan pelanggan"),
    created_at: requiredString(value.created_at, "waktu catatan"),
    created_by: requiredString(value.created_by, "pembuat catatan"),
  };
}

function parsePage(value: unknown): CustomerPage {
  if (!isRecord(value) || !Array.isArray(value.items)) {
    throw new CustomerServiceError("Format daftar pelanggan dari server tidak valid.");
  }
  return {
    items: value.items.map(parseCustomer),
    total: safeCount(value.total, "jumlah pelanggan"),
    limit: safeCount(value.limit, "batas halaman"),
    offset: safeCount(value.offset, "offset halaman"),
  };
}

export function customerPhoneError(phone: string): string | null {
  if (!/^[0-9+().\s-]+$/.test(phone)) {
    return "Gunakan angka, spasi, +, tanda kurung, titik, atau tanda hubung.";
  }
  const digits = phone.replace(/\D/g, "").length;
  return digits < 9 || digits > 15
    ? "Nomor telepon harus memiliki 9 sampai 15 digit."
    : null;
}

export async function listCustomers(input: {
  search: string;
  category: CustomerCategory | null;
  status: CustomerStatus;
  limit: number;
  offset: number;
}): Promise<CustomerPage> {
  const { data, error } = await supabase.rpc("master_customer_list", {
    p_search: input.search || null,
    p_category: input.category,
    p_status: input.status,
    p_limit: input.limit,
    p_offset: input.offset,
  });
  return parsePage(
    unwrap(data, error, "Gagal memuat daftar pelanggan."),
  );
}

export async function getCustomer(customerId: string): Promise<CustomerDetail> {
  const { data, error } = await supabase.rpc("master_customer_get", {
    p_id: customerId,
  });
  const result = unwrap<unknown>(
    data,
    error,
    "Gagal memuat detail pelanggan.",
  );
  if (!isRecord(result) || !Array.isArray(result.notes)) {
    throw new CustomerServiceError("Format detail pelanggan dari server tidak valid.");
  }
  return {
    ...parseCustomer(result),
    notes: result.notes.map(parseNote),
  };
}

export async function upsertCustomer(input: {
  id?: string;
  name: string;
  phone: string;
  address: string;
  category: CustomerCategory;
  isActive: boolean;
}): Promise<Customer> {
  const phoneError = customerPhoneError(input.phone);
  if (phoneError) throw new CustomerServiceError(phoneError, "MD02");
  const { data, error } = await supabase.rpc("master_customer_upsert", {
    p_name: input.name.trim(),
    p_phone: input.phone,
    p_address: input.address,
    p_category: input.category,
    p_is_active: input.isActive,
    p_id: input.id ?? null,
  });
  return parseCustomer(
    unwrap(data, error, "Gagal menyimpan pelanggan."),
  );
}

export async function addCustomerNote(
  customerId: string,
  note: string,
): Promise<CustomerNote> {
  const length = Array.from(note).length;
  if (length === 0 || length > 1000 || note.trim().length === 0) {
    throw new CustomerServiceError(
      "Catatan wajib diisi dan maksimal 1000 karakter.",
      "MD02",
    );
  }
  const { data, error } = await supabase.rpc("master_customer_note_add", {
    p_customer_id: customerId,
    p_note: note,
  });
  return parseNote(
    unwrap(data, error, "Gagal menyimpan catatan pelanggan."),
  );
}
