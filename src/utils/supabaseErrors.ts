/**
 * Pemetaan galat Supabase (AuthError dan SQLSTATE kustom dari
 * migration fondasi, lihat header 20261203210001) menjadi pesan
 * yang dapat ditampilkan ke pengguna.
 */

import type { AuthError, PostgrestError } from "@supabase/supabase-js";

export type AppErrorKind =
  | "invalid-credentials"
  | "email-not-confirmed"
  | "account-disabled"
  | "rate-limited"
  | "network"
  | "session-invalid"
  | "forbidden"
  | "profile-unavailable"
  | "cashier-session-conflict"
  | "cashier-session-expired"
  | "unexpected";

export interface AppErrorInfo {
  kind: AppErrorKind;
  message: string;
}

/**
 * SQLSTATE kustom dari RPC fondasi:
 *   AUTH1 : belum terautentikasi / profil tidak aktif
 *   AUTH2 : role tidak diizinkan
 *   SES01 : tidak ada sesi kasir aktif untuk pengguna ini
 *   SES02 : fencing gagal (sesi bukan sesi aktif global / epoch basi)
 *   SES03 : sesi kasir kedaluwarsa
 *   SES04 : sudah ada sesi aktif global milik pengguna lain
 */
const RPC_CODE_INFO: Record<string, { kind: AppErrorKind; message: string }> = {
  AUTH1: {
    kind: "session-invalid",
    message: "Sesi tidak valid atau profil tidak aktif. Silakan masuk kembali.",
  },
  AUTH2: {
    kind: "forbidden",
    message: "Anda tidak memiliki izin untuk tindakan ini.",
  },
  SES01: {
    kind: "cashier-session-conflict",
    message: "Tidak ada sesi kasir aktif untuk pengguna ini.",
  },
  SES02: {
    kind: "cashier-session-conflict",
    message: "Sesi kasir tidak lagi menjadi sesi aktif (fencing gagal).",
  },
  SES03: {
    kind: "cashier-session-expired",
    message: "Sesi kasir telah kedaluwarsa.",
  },
  SES04: {
    kind: "cashier-session-conflict",
    message: "Sudah ada sesi kasir aktif milik pengguna lain.",
  },
};

const AUTH_CODE_INFO: Record<string, { kind: AppErrorKind; message: string }> = {
  invalid_credentials: {
    kind: "invalid-credentials",
    message: "Email atau kata sandi salah.",
  },
  user_not_found: {
    kind: "invalid-credentials",
    message: "Email atau kata sandi salah.",
  },
  email_not_confirmed: {
    kind: "email-not-confirmed",
    message: "Email belum dikonfirmasi. Hubungi pemilik toko.",
  },
  user_banned: {
    kind: "account-disabled",
    message: "Akun ini telah dinonaktifkan.",
  },
  over_request_rate_limit: {
    kind: "rate-limited",
    message: "Terlalu banyak percobaan. Tunggu sebentar lalu coba lagi.",
  },
  request_timeout: {
    kind: "network",
    message: "Koneksi ke server autentikasi melebihi batas waktu.",
  },
};

function networkish(error: { message?: string; status?: number }): boolean {
  const text = (error.message ?? "").toLowerCase();
  return (
    text.includes("fetch") ||
    text.includes("network") ||
    text.includes("timeout") ||
    error.status === 0
  );
}

export function describeSignInError(error: AuthError): AppErrorInfo {
  if (error.code && AUTH_CODE_INFO[error.code]) {
    return AUTH_CODE_INFO[error.code];
  }

  if (networkish(error)) {
    return {
      kind: "network",
      message: "Tidak dapat menghubungi server autentikasi. Periksa koneksi.",
    };
  }

  return {
    kind: "unexpected",
    message: `Gagal masuk: ${error.message}`,
  };
}

export function describeRpcError(error: PostgrestError): AppErrorInfo | null {
  if (error.code && RPC_CODE_INFO[error.code]) {
    return RPC_CODE_INFO[error.code];
  }

  return null;
}

export function describeUnexpectedError(error: unknown): AppErrorInfo {
  const message = error instanceof Error ? error.message : String(error);
  return {
    kind: "unexpected",
    message: `Terjadi galat yang tidak diharapkan: ${message}`,
  };
}
