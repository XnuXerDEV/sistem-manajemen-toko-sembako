import { supabase } from "../lib/supabase";
import { unwrapRpcResult, type AppErrorInfo } from "../utils/supabaseErrors";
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

export class CashierSessionError extends Error {
  readonly info: AppErrorInfo;
  constructor(info: AppErrorInfo) {
    super(info.message);
    this.name = "CashierSessionError";
    this.info = info;
  }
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

  if (error) throw error;

  const result = unwrapRpcResult<CashierSessionInfo>(data);
  if (!result.ok) {
    throw new CashierSessionError(result.error);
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

export async function forceTakeoverSession(reason: string): Promise<CashierSessionInfo> {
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

  const result = unwrapRpcResult<{ session: CashierSessionInfo }>(data);
  if (!result.ok) {
    throw new CashierSessionError(result.error);
  }

  return result.data.session;
}
