import { useAuth } from "../auth/useAuth";
import { ROLE_LABELS } from "../components/RoleRoute";
import { AccessDenied } from "../components/ui/AccessDenied";
import type { RoleCode } from "../auth/types";

interface AccessDeniedPageProps {
  requiredRoles: readonly RoleCode[];
}

export function AccessDeniedPage({ requiredRoles }: AccessDeniedPageProps) {
  const { user } = useAuth();
  const allowed = requiredRoles.map((role) => ROLE_LABELS[role]).join(", ");

  return (
    <AccessDenied
      description={`Halaman ini tersedia untuk: ${allowed}.${user ? ` Role Anda saat ini: ${ROLE_LABELS[user.role]}.` : ""} Data tetap dilindungi di server melalui RLS dan RPC.`}
    />
  );
}
