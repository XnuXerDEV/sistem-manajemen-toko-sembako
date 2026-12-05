import { Link } from "react-router-dom";
import { useAuth } from "../auth/useAuth";

const ROLE_EXPLANATION: Record<string, string> = {
  OWNER: "Pemilik toko: akses penuh termasuk area manajemen dan audit.",
  ADMIN: "Admin: pengelolaan operasional, stok, pembelian, dan kasir.",
  CASHIER: "Kasir: pelaksana transaksi penjualan pada sesi kasir aktif.",
};

export function HomePage() {
  const { user } = useAuth();

  if (!user) {
    return null;
  }

  return (
    <section className="page-card" aria-labelledby="home-title">
      <p className="eyebrow">BERANDA</p>
      <h1 id="home-title">Selamat bekerja, {user.fullName}.</h1>
      <p className="description">
        {ROLE_EXPLANATION[user.role] ?? ""}
      </p>

      <div className="status-row">
        <span className="status-dot" />
        <span>
          Sesi aktif via Supabase Auth · Modul operasional dibangun bertahap
        </span>
      </div>

      <p className="description">
        Halaman yang tersedia untuk Anda saat ini:{" "}
        <Link to="/kasir" className="inline-link">
          Kasir
        </Link>{" "}
        dan{" "}
        <Link to="/admin" className="inline-link">
          Manajemen
        </Link>{" "}
        (tampil sesuai role Anda). Coba buka halaman di luar role untuk melihat
        proteksi akses.
      </p>
    </section>
  );
}
