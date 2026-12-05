import { useState } from "react";
import { forceTakeoverSession, CashierSessionError } from "../services/cashierService";
import type { CashierSessionInfo } from "../services/cashierService";
import { reauthenticateWithPassword } from "../services/authService";
import { ensureOnline } from "../services/statusService";

export function AdminPage() {
  const [reason, setReason] = useState("");
  const [password, setPassword] = useState("");
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [success, setSuccess] = useState<CashierSessionInfo | null>(null);
  const [showConfirm, setShowConfirm] = useState(false);

  const handleTakeover = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!reason.trim()) {
      setError("Alasan Force Takeover wajib diisi.");
      return;
    }
    if (!password) {
      setError("Masukkan password Anda untuk melakukan Force Takeover.");
      return;
    }

    setLoading(true);
    setError(null);
    setSuccess(null);

    try {
      if (!(await ensureOnline())) {
        throw new Error("Tidak terhubung ke server. Periksa internet lalu coba lagi.");
      }
      await reauthenticateWithPassword(password);
      const newSession = await forceTakeoverSession(reason.trim());
      setSuccess(newSession);
      setReason("");
      setShowConfirm(false);
    } catch (err) {
      if (err instanceof CashierSessionError) {
        setError(err.info.message);
      } else if (err instanceof Error) {
        setError(err.message);
      } else {
        setError("Gagal melakukan Force Takeover.");
      }
    } finally {
      setPassword("");
      setLoading(false);
    }
  };

  return (
    <section className="space-y-6" aria-labelledby="admin-title">
      <div className="rounded-lg border bg-white p-6 shadow-sm">
        <p className="text-xs font-bold uppercase tracking-wider text-blue-600">MANAJEMEN</p>
        <h1 id="admin-title" className="mt-1 text-2xl font-bold text-gray-900">Area Manajemen & Kontrol Sesi</h1>
        <p className="mt-2 text-sm text-gray-600">
          Halaman ini dibatasi untuk role OWNER dan ADMIN. Server fondasi membatasi data sensitif (audit, perangkat, sesi) melalui RLS dan RPC.
        </p>
      </div>

      {/* Panel Force Takeover Sesi Kasir */}
      <div className="rounded-lg border border-red-200 bg-white p-6 shadow-sm">
        <div className="mb-4">
          <h2 className="text-lg font-bold text-red-900">Force Takeover Sesi Kasir</h2>
          <p className="text-sm text-gray-600">
            Gunakan fitur ini jika sesi kasir aktif terblokir, kasir sebelumnya tidak melepaskan sesi, atau perangkat mengalami masalah. Tindakan ini mencabut sesi lama dan membuka sesi baru atas nama Anda.
          </p>
        </div>

        {error && (
          <div className="mb-4 rounded-md bg-red-50 p-3 text-sm text-red-700">
            {error}
          </div>
        )}

        {success && (
          <div className="mb-4 rounded-md bg-green-50 p-3 text-sm text-green-800">
            <p className="font-bold">Force Takeover Berhasil!</p>
            <p className="text-xs">ID Sesi Baru: {success.session_id} | Epoch: {success.epoch}</p>
          </div>
        )}

        {!showConfirm ? (
          <button
            type="button"
            onClick={() => setShowConfirm(true)}
            className="rounded-md bg-red-600 px-4 py-2 text-sm font-semibold text-white hover:bg-red-700 focus:outline-none focus:ring-2 focus:ring-red-500 focus:ring-offset-2"
          >
            Mulai Force Takeover
          </button>
        ) : (
          <form onSubmit={handleTakeover} className="space-y-4 rounded-md bg-red-50 p-4">
            <div>
              <label
                htmlFor="takeover-password"
                className="block text-sm font-medium text-red-900"
              >
                Password Anda
              </label>
              <input
                id="takeover-password"
                type="password"
                autoComplete="current-password"
                required
                value={password}
                onChange={(e) => setPassword(e.target.value)}
                className="mt-1 block w-full rounded-md border border-red-300 p-2 text-sm shadow-sm focus:border-red-500 focus:outline-none focus:ring-red-500"
              />
            </div>
            <div>
              <label className="block text-sm font-medium text-red-900">
                Alasan Pengambilalihan Sesi (Wajib untuk Audit)
              </label>
              <textarea
                required
                rows={3}
                value={reason}
                onChange={(e) => setReason(e.target.value)}
                placeholder="Contoh: Kasir pulang tanpa logout / perangkat kasir mengalami crash"
                className="mt-1 block w-full rounded-md border border-red-300 p-2 text-sm shadow-sm focus:border-red-500 focus:outline-none focus:ring-red-500"
              />
            </div>

            <div className="flex items-center space-x-3">
              <button
                type="submit"
                disabled={loading}
                className="rounded-md bg-red-600 px-4 py-2 text-sm font-semibold text-white hover:bg-red-700 disabled:opacity-50"
              >
                {loading ? "Memproses..." : "Konfirmasi & Ambil Alih"}
              </button>
              <button
                type="button"
                disabled={loading}
                onClick={() => {
                  setShowConfirm(false);
                  setError(null);
                }}
                className="rounded-md border border-gray-300 bg-white px-4 py-2 text-sm font-semibold text-gray-700 hover:bg-gray-50"
              >
                Batal
              </button>
            </div>
          </form>
        )}
      </div>
    </section>
  );
}
