import { Link } from "react-router-dom";
import { useAuth } from "../auth/useAuth";
import { ROLE_LABELS } from "../components/RoleRoute";
import type { RoleCode } from "../auth/types";

interface AccessDeniedPageProps {
  requiredRoles: RoleCode[];
}

export function AccessDeniedPage({ requiredRoles }: AccessDeniedPageProps) {
  const { user } = useAuth();
  const allowed = requiredRoles.map((role) => ROLE_LABELS[role]).join(", ");

  return (
    <section className="page-card" aria-labelledby="denied-title">
      <p className="eyebrow">AKSES DITOLAK</p>
      <h1 id="denied-title">Anda tidak memiliki akses ke halaman ini.</h1>
      <p className="description">
        Halaman ini tersedia untuk: {allowed}.
        {user
          ? ` Role Anda saat ini: ${ROLE_LABELS[user.role]}.`
          : ""}
      </p>
      <p className="description">
        Batasan halaman hanya berlaku di antarmuka. Data di server tetap
        dilindungi RLS dan RPC sesuai fondasi yang berlaku.
      </p>
      <Link to="/" className="btn-primary inline-button">
        Kembali ke beranda
      </Link>
    </section>
  );
}
