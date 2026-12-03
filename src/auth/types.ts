/**
 * Tipe bersama untuk fondasi autentikasi frontend.
 *
 * Kontrak yang dipakai mengikuti fondasi database lokal proyek
 * (supabase/migrations): role dibaca dari tabel `public.profiles`
 * (bukan dari klaim JWT) dan hanya nilai OWNER, ADMIN, CASHIER yang sah.
 */

export type RoleCode = "OWNER" | "ADMIN" | "CASHIER";

export const ALL_ROLES: RoleCode[] = ["OWNER", "ADMIN", "CASHIER"];

export interface AppProfile {
  user_id: string;
  full_name: string;
  role_code: RoleCode;
  is_active: boolean;
}

export interface AppUser {
  id: string;
  email: string | null;
  fullName: string;
  role: RoleCode;
}

export type AuthStatus = "checking" | "authenticated" | "unauthenticated";

/**
 * Alasan status `unauthenticated`:
 * - null            : kondisi awal, belum pernah masuk.
 * - logged-out      : pengguna menekan tombol keluar.
 * - session-expired : sesi Supabase berakhir (mis. refresh token kedaluwarsa).
 * - profile-unavailable : profil tidak dapat diverifikasi dari server
 *   (tidak ditemukan, tidak aktif, atau akses ditolak RLS).
 */
export type UnauthenticatedReason =
  | null
  | "logged-out"
  | "session-expired"
  | "profile-unavailable";

export interface AuthContextValue {
  status: AuthStatus;
  user: AppUser | null;
  unauthenticatedReason: UnauthenticatedReason;
  login: (email: string, password: string) => Promise<void>;
  logout: () => Promise<void>;
}
