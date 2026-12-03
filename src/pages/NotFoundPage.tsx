import { Link } from "react-router-dom";

export function NotFoundPage() {
  return (
    <section className="page-card" aria-labelledby="notfound-title">
      <p className="eyebrow">404</p>
      <h1 id="notfound-title">Halaman tidak ditemukan.</h1>
      <p className="description">
        Alamat yang Anda buka tidak tersedia pada aplikasi ini.
      </p>
      <Link to="/" className="btn-primary inline-button">
        Kembali ke beranda
      </Link>
    </section>
  );
}
