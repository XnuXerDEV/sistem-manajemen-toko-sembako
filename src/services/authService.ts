/**
 * Service autentikasi frontend di atas Supabase Auth.
 *
 * Mekanisme masuk yang dipakai: `signInWithPassword` (email + kata sandi),
 * satu-satunya kontrak Auth yang benar-benar tersedia pada fondasi saat ini:
 * pengguna hidup di `auth.users` (ber-email), pendaftaran publik dimatikan
 * (`enable_signup = false`), dan belum ada Edge Function/RPC untuk
 * verifikasi PIN.
 *
 * Catatan: mekanisme ini adalah asumsi sementara. Belum ada migration atau
 * RPC yang menetapkan cara pengguna masuk (menunggu keputusan pemilik pada
 * Issue #4 di XnuXerDEV/ai-virtual-office). Fondasi database menyiapkan
 * `user_credentials.pin_hash` (Argon2id) yang direncanakan diverifikasi
 * lewat Edge Function yang belum ada. Bila PIN dipilih, titik penggantinya
 * adalah `loginWithPassword` dan formulir di LoginPage; AuthProvider dan
 * role guard tidak bergantung padanya.
 */

import type { Session } from "@supabase/supabase-js";
import { supabase } from "../lib/supabase";
import {
  describeSignInError,
  describeUnexpectedError,
  type AppErrorInfo,
} from "../utils/supabaseErrors";

export class LoginFailedError extends Error {
  readonly info: AppErrorInfo;

  constructor(info: AppErrorInfo) {
    super(info.message);
    this.name = "LoginFailedError";
    this.info = info;
  }
}

export async function loginWithPassword(
  email: string,
  password: string,
): Promise<Session> {
  const result = await supabase.auth
    .signInWithPassword({ email, password })
    .catch((cause: unknown) => {
      // Galat di lapisan transport (mis. jaringan) tidak selalu kembali
      // sebagai AuthError; bungkus agar UI tetap menampilkan pesan jelas.
      throw new LoginFailedError(describeUnexpectedError(cause));
    });

  if (result.error) {
    throw new LoginFailedError(describeSignInError(result.error));
  }

  if (!result.data.session) {
    throw new LoginFailedError({
      kind: "unexpected",
      message: "Sesi tidak diterima dari server autentikasi.",
    });
  }

  return result.data.session;
}

export async function reauthenticateWithPassword(
  password: string,
): Promise<void> {
  try {
    const { data, error } = await supabase.auth.getSession();
    const email = data.session?.user.email;
    if (error || !email) {
      throw new Error("Password salah.");
    }

    const result = await supabase.auth.signInWithPassword({ email, password });
    if (result.error || !result.data.session) {
      throw new Error("Password salah.");
    }
  } catch {
    throw new Error("Password salah.");
  }
}

export async function getExistingSession(): Promise<Session | null> {
  const { data, error } = await supabase.auth.getSession();

  if (error) {
    // Sesuaikan kontrak supabase-js: getSession tidak melempar untuk
    // sesi kedaluwarsa; galat berarti penyimpanan lokal tidak terbaca.
    return null;
  }

  return data.session ?? null;
}

export function subscribeToAuthEvents(
  handler: (event: string, session: Session | null) => void,
): () => void {
  const { data } = supabase.auth.onAuthStateChange((event, session) => {
    handler(event, session);
  });

  return () => data.subscription.unsubscribe();
}

export async function signOut(): Promise<void> {
  await supabase.auth.signOut();
}
