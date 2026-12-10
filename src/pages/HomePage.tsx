import { Link } from "react-router-dom";
import { useAuth } from "../auth/useAuth";
import { Card } from "../components/ui/Card";
import { StatusBadge } from "../components/ui/StatusBadge";

const ROLE_EXPLANATION: Record<string, string> = {
  OWNER: "Kelola data dan pengaturan toko melalui modul yang tersedia.",
  ADMIN: "Kelola data operasional dan sesi kasir.",
  CASHIER: "Buka sesi kasir untuk melanjutkan pekerjaan.",
};

export function HomePage() {
  const { user } = useAuth();

  if (!user) {
    return null;
  }

  const roleLabel = user.role === "OWNER" ? "Pemilik" : user.role === "ADMIN" ? "Admin" : "Kasir";
  const destination = user.role === "CASHIER" ? "/kasir" : "/produk";
  const destinationLabel = user.role === "CASHIER" ? "Buka meja kasir" : "Kelola produk";

  return (
    <div className="mx-auto max-w-5xl">
      <div className="mb-6 flex flex-wrap items-center justify-between gap-4">
        <div>
          <h1 className="text-2xl font-semibold tracking-tight text-on-surface sm:text-3xl">
            Selamat bekerja, {user.fullName}.
          </h1>
          <p className="mt-2 text-sm text-on-surface-variant">
            {ROLE_EXPLANATION[user.role]}
          </p>
        </div>
        <StatusBadge kind="neutral">{roleLabel}</StatusBadge>
      </div>

      <Card className="border-l-4 border-l-primary">
        <p className="text-sm leading-6 text-on-surface-variant">
          Modul tersedia muncul di navigasi. Perubahan data dikonfirmasi oleh
          server; tidak ada transaksi yang disimpan secara luring.
        </p>
        <Link
          to={destination}
          className="mt-5 inline-flex min-h-11 items-center rounded-sm bg-primary px-4 font-semibold text-on-primary hover:bg-primary-container"
        >
          {destinationLabel}
        </Link>
      </Card>
    </div>
  );
}
