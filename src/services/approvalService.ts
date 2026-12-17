import { supabase } from "../lib/supabase";
import {
  asRecord,
  optString,
  parseRpcResponse,
  reqArray,
  reqBoolean,
  reqCount,
  reqString,
  type ParsedRpc,
} from "./rpcService";

/**
 * Layanan PIN dan persetujuan Pemilik/Admin (Tahap 7a).
 * PIN tidak pernah disimpan di state bertahan/log/URL; hanya dikirim sekali
 * ke RPC lalu dibuang pemanggil.
 */
export class ApprovalServiceError extends Error {
  readonly code?: string;
  readonly details?: Record<string, unknown>;

  constructor(
    message: string,
    code?: string,
    details?: Record<string, unknown>,
  ) {
    super(message);
    this.name = "ApprovalServiceError";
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
    throw new ApprovalServiceError(parsed.message, parsed.code, parsed.details);
  }
  return parsed.data;
}

export interface PinStatus {
  hasPin: boolean;
  locked: boolean;
  lockedSecondsRemaining: number;
  pinUpdatedAt: string | null;
}

export async function pinStatus(): Promise<PinStatus> {
  const { data, error } = await supabase.rpc("pin_status", {});
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat status PIN."),
    "status PIN",
  );
  return {
    hasPin: reqBoolean(record, "has_pin"),
    locked: reqBoolean(record, "locked"),
    lockedSecondsRemaining: reqCount(record, "locked_seconds_remaining"),
    pinUpdatedAt: optString(record, "pin_updated_at"),
  };
}

export interface PinSetResult {
  hasPin: true;
  pinUpdatedAt: string | null;
}

export async function pinSet(input: {
  newPin: string;
  currentPin?: string | null;
}): Promise<PinSetResult> {
  const { data, error } = await supabase.rpc("pin_set", {
    p_new_pin: input.newPin,
    p_current_pin: input.currentPin ?? null,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal menyimpan PIN."),
    "hasil PIN",
  );
  return {
    hasPin: true,
    pinUpdatedAt: optString(record, "pin_updated_at"),
  };
}

export async function pinResetForUser(input: {
  userId: string;
  reason: string;
}): Promise<{ userId: string; hasPin: false }> {
  const { data, error } = await supabase.rpc("pin_reset_for_user", {
    p_user_id: input.userId,
    p_reason: input.reason,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal mereset PIN."),
    "hasil reset PIN",
  );
  return { userId: reqString(record, "user_id"), hasPin: false };
}

export interface Approver {
  userId: string;
  fullName: string;
  role: string;
}

export async function approvalApproverList(): Promise<Approver[]> {
  const { data, error } = await supabase.rpc("approval_approver_list", {});
  const record = asRecord(
    unwrap<unknown>(data, error, "Gagal memuat daftar penyetuju."),
    "daftar penyetuju",
  );
  return reqArray(record, "items").map((value) => {
    const item = asRecord(value, "penyetuju");
    return {
      userId: reqString(item, "user_id"),
      fullName: reqString(item, "full_name"),
      role: reqString(item, "role"),
    };
  });
}

export type ApprovalAction =
  | "DISCOUNT"
  | "BELOW_COST_SALE"
  | "RECEIVABLE_PAYMENT"
  | "CASH_EXPENSE"
  | "CASH_SESSION"
  | "RETURN"
  | "VOID_CORRECTION";

export interface ApprovalGrant {
  approvalId: string;
  action: string;
  expiresAt: string;
  approverName: string;
}

export async function approvalGrant(input: {
  approverUserId: string;
  pin: string;
  action: ApprovalAction;
  subject: Record<string, unknown>;
  amount: string;
  deviceKey: string;
}): Promise<ApprovalGrant> {
  const { data, error } = await supabase.rpc("approval_grant", {
    p_approver_user_id: input.approverUserId,
    p_pin: input.pin,
    p_action: input.action,
    p_subject: input.subject,
    p_amount: input.amount,
    p_device_key: input.deviceKey,
  });
  const record = asRecord(
    unwrap<unknown>(data, error, "Persetujuan gagal."),
    "persetujuan",
  );
  return {
    approvalId: reqString(record, "approval_id"),
    action: reqString(record, "action"),
    expiresAt: reqString(record, "expires_at"),
    approverName: reqString(record, "approver_name"),
  };
}
