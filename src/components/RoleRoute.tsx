/**
 * Guard rute berbasis role.
 *
 * Catatan keamanan (jujur sesuai fondasi saat ini): guard ini membatasi
 * navigasi dan tampilan di frontend saja. Pengamanan sesungguhnya berada
 * di server: RLS default-deny, GRANT/REVOKE, dan RPC fondasi yang sudah
 * memvalidasi role dari tabel profiles. Menyembunyikan menu/halaman di
 * frontend TIDAK menggantikan proteksi server.
 */

import { Navigate, useLocation } from "react-router-dom";
import type { ReactNode } from "react";
import { useAuth } from "../auth/useAuth";
import type { RoleCode } from "../auth/types";
import { LoadingScreen } from "./LoadingScreen";
import { AccessDeniedPage } from "../pages/AccessDeniedPage";

const ROLE_LABEL: Record<RoleCode, string> = {
  OWNER: "Pemilik (OWNER)",
  ADMIN: "Admin (ADMIN)",
  CASHIER: "Kasir (CASHIER)",
};

interface RoleRouteProps {
  allow: readonly RoleCode[];
  children: ReactNode;
}

export function RoleRoute({ allow, children }: RoleRouteProps) {
  const { status, user } = useAuth();
  const location = useLocation();

  if (status === "checking") {
    return <LoadingScreen label="Memeriksa sesi..." />;
  }

  if (status === "unauthenticated") {
    return (
      <Navigate to="/login" replace state={{ from: location.pathname }} />
    );
  }

  if (!user || !allow.includes(user.role)) {
    return <AccessDeniedPage requiredRoles={allow} />;
  }

  return <>{children}</>;
}

export { ROLE_LABEL as ROLE_LABELS };
