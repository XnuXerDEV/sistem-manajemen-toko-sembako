export function AdminPage() {
  return (
    <section className="page-card" aria-labelledby="admin-title">
      <p className="eyebrow">MANAJEMEN</p>
      <h1 id="admin-title">Area manajemen</h1>
      <p className="description">
        Halaman ini dibatasi untuk role OWNER dan ADMIN. Pengelolaan stok,
        pembelian, audit, dan pengaturan akan dibangun pada tahap
        berikutnya.
      </p>
      <p className="description">
        Server fondasi sudah membatasi data manajemen (audit, perangkat,
        sesi) untuk OWNER/ADMIN melalui RLS <code>is_owner_or_admin()</code>;
        antarmuka di sini hanya mengikuti batasan tersebut.
      </p>
    </section>
  );
}
