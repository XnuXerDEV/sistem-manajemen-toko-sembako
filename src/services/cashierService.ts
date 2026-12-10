import { supabase } from "../lib/supabase";
import {
  describeRpcError,
  unwrapRpcResult,
  type AppErrorInfo,
} from "../utils/supabaseErrors";
import { ensureOnline } from "./statusService";

export interface CashierSessionInfo {
  session_id: string;
  epoch: number;
  status: string;
  started_at: string;
  expires_at: string;
  seconds_remaining?: number;
  device_id?: string;
}

export interface ForceTakeoverResult {
  revoked_session_id: string | null;
  epoch: number;
}

export class CashierSessionError extends Error {
  readonly info: AppErrorInfo;
  readonly code?: string;
  constructor(info: AppErrorInfo, code?: string) {
    super(info.message);
    this.name = "CashierSessionError";
    this.info = info;
    this.code = code;
  }
}

function getRpcResponseCode(response: unknown): string | undefined {
  if (typeof response !== "object" || response === null) return undefined;
  const envelope = response as Record<string, unknown>;
  if (typeof envelope.code === "string") return envelope.code;
  if (typeof envelope.error !== "object" || envelope.error === null) {
    return undefined;
  }
  const error = envelope.error as Record<string, unknown>;
  return typeof error.code === "string" ? error.code : undefined;
}

// Fallback memori bila localStorage tidak bisa diakses
let memoryDeviceKey: string | null = null;

export function getDeviceKey(): string {
  const KEY = "toko_sembako_device_key";
  try {
    let key = localStorage.getItem(KEY);
    if (!key) {
      key = crypto.randomUUID();
      localStorage.setItem(KEY, key);
    }
    return key;
  } catch {
    if (!memoryDeviceKey) {
      memoryDeviceKey = crypto.randomUUID();
    }
    return memoryDeviceKey;
  }
}

function getDeviceMetadata() {
  return {
    device_key: getDeviceKey(),
    device_name: "Browser",
    user_agent: navigator.userAgent,
    platform: navigator.platform,
  };
}

async function checkOnlineOrThrow() {
  const online = await ensureOnline();
  if (!online) {
    throw new Error("Tidak terhubung ke server. Periksa internet lalu coba lagi.");
  }
}

export async function openCashierSession(): Promise<CashierSessionInfo> {
  await checkOnlineOrThrow();
  const meta = getDeviceMetadata();
  const { data, error } = await supabase.rpc("cashier_session_open", {
    p_device_key: meta.device_key,
    p_device_name: meta.device_name,
    p_user_agent: meta.user_agent,
    p_platform: meta.platform,
  });

  if (error) {
    const info = describeRpcError(error);
    if (info) throw new CashierSessionError(info, error.code);
    throw error;
  }

  const result = unwrapRpcResult<CashierSessionInfo>(data);
  if (!result.ok) {
    throw new CashierSessionError(result.error, getRpcResponseCode(data));
  }

  return result.data;
}

export async function validateCashierSession(): Promise<CashierSessionInfo> {
  await checkOnlineOrThrow();
  const { data, error } = await supabase.rpc("cashier_session_validate");

  if (error) throw error;

  const result = unwrapRpcResult<CashierSessionInfo>(data);
  if (!result.ok) {
    throw new CashierSessionError(result.error);
  }

  return result.data;
}

export async function releaseCashierSession(): Promise<void> {
  await checkOnlineOrThrow();
  const { data, error } = await supabase.rpc("cashier_session_release");

  if (error) throw error;

  const result = unwrapRpcResult<Record<string, unknown>>(data);
  if (!result.ok) {
    throw new CashierSessionError(result.error);
  }
}

export async function forceTakeoverSession(reason: string): Promise<ForceTakeoverResult> {
  await checkOnlineOrThrow();
  const meta = getDeviceMetadata();
  const { data, error } = await supabase.rpc("cashier_session_force_takeover", {
    p_reason: reason,
    p_device_key: meta.device_key,
    p_device_name: meta.device_name,
    p_user_agent: meta.user_agent,
    p_platform: meta.platform,
  });

  if (error) throw error;

  const result = unwrapRpcResult<ForceTakeoverResult>(data);
  if (!result.ok) {
    throw new CashierSessionError(result.error);
  }

  return result.data;
}
