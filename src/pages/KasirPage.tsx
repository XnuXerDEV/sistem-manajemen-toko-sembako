export function KasirPage() {
  return (
    <section className="page-card" aria-labelledby="kasir-title">
      <p className="eyebrow">MODUL KASIR</p>
      <h1 id="kasir-title">Area kasir</h1>
      <p className="description">
        Halaman ini dibatasi untuk role CASHIER. Modul transaksi penjualan
        akan dibangun pada tahap berikutnya sesuai PRD dan TDD.
      </p>
      <p className="description">
        Saat modul POS aktif, halaman ini akan membuka sesi kasir lewat RPC
        <code> cashier_session_open</code> yang sudah tersedia di fondasi
        server, dengan fencing token epoch untuk menolak sesi lama.
      </p>
    </section>
  );
}
