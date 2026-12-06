/**
 * Service profil: membaca role pengguna dari server (tabel
 * `public.profiles`), sesuai keputusan fondasi bahwa kebenaran role
 * dibaca dari tabel, bukan dari klaim JWT.
 *
 * RLS `profiles_select_self_or_manager` mengizinkan pembacaan profil
 * sendiri hanya untuk pengguna aktif. Akibatnya, profil yang tidak
 * ditemukan atau tidak aktif kembali sebagai baris kosong — kondisi ini
 * dibungkus sebagai ProfileUnavailableError dan pemanggil (AuthProvider)
 * menanggapinya dengan mengakhiri sesi frontend (fail closed).
 */

import { supabase } from "../lib/supabase";
import type { AppProfile } from "../auth/types";

export class ProfileUnavailableError extends Error {
  constructor(
    message = "Profil pengguna tidak ditemukan atau tidak aktif.",
  ) {
    super(message);
    this.name = "ProfileUnavailableError";
  }
}

export async function fetchOwnProfile(userId: string): Promise<AppProfile> {
  const { data, error } = await supabase
    .from("profiles")
    .select("user_id, full_name, role_code, is_active")
    .eq("user_id", userId)
    .maybeSingle();

  if (error || !data) {
    throw new ProfileUnavailableError();
  }

  if (!data.is_active) {
    throw new ProfileUnavailableError("Profil pengguna tidak aktif.");
  }

  return {
    user_id: data.user_id,
    full_name: data.full_name,
    role_code: data.role_code,
    is_active: data.is_active,
  };
}
