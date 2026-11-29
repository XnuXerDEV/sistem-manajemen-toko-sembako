function App() {
  return (
    <main className="app-shell">
      <section className="welcome-card" aria-labelledby="app-title">
        <div className="brand-mark" aria-hidden="true">
          <span>TS</span>
        </div>

        <p className="eyebrow">SISTEM MANAJEMEN TOKO</p>
        <h1 id="app-title">Fondasi aplikasi berhasil disiapkan.</h1>
        <p className="description">
          Kerangka awal sudah tersedia. Modul kasir, produk, persediaan,
          pembelian, dan keuangan akan dibangun bertahap sesuai dokumen
          kebutuhan yang telah disetujui.
        </p>

        <div className="status-row">
          <span className="status-dot" />
          <span>Mode pengembangan · Belum terhubung ke database</span>
        </div>
      </section>

      <footer className="app-footer">
        Tahap fondasi proyek · Versi 0.1.0
      </footer>
    </main>
  );
}

export default App;
