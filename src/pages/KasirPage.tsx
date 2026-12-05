import { useEffect, useState } from "react";
import {
  validateCashierSession,
  openCashierSession,
  releaseCashierSession,
  CashierSessionError,
} from "../services/cashierService";
import type { CashierSessionInfo } from "../services/cashierService";
import { LoadingScreen } from "../components/LoadingScreen";
import { useConnectionStatus } from "../services/statusService";

/**
 * KasirPage: Halaman operasional kasir.
 * Menangani validasi sesi kasir global, pembukaan sesi, dan pelepasan sesi.
 */

export function KasirPage() {
  const [session, setSession] = useState<CashierSessionInfo | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const { status: connectionStatus } = useConnectionStatus();

  useEffect(() => {
    void checkSession();
  }, []);

  async function checkSession() {
    setLoading(true);
    setError(null);
    try {
      const activeSession = await validateCashierSession();
      setSession(activeSession);
    } catch (err) {
      if (err instanceof CashierSessionError) {
        if (
          err.info.kind === "cashier-session-conflict" ||
          err.info.kind === "cashier-session-expired"
        ) {
          setSession(null);
        } else {
          setError(err.info.message);
        }
      } else {
        setError("Gagal memvalidasi sesi kasir.");
      }
    } finally {
      setLoading(false);
    }
  }

  async function handleOpenSession() {
    setLoading(true);
    setError(null);
    try {
      const newSession = await openCashierSession();
      setSession(newSession);
    } catch (err) {
      if (err instanceof CashierSessionError) {
        setError(err.info.message);
      } else {
        setError("Gagal membuka sesi kasir.");
      }
    } finally {
      setLoading(false);
    }
  }

  async function handleReleaseSession() {
    if (!confirm("Apakah Anda yakin ingin menutup/melepas sesi kasir ini?")) {
      return;
    }
    setLoading(true);
    setError(null);
    try {
      await releaseCashierSession();
      setSession(null);
    } catch (err) {
      if (err instanceof CashierSessionError) {
        setError(err.info.message);
      } else {
        setError("Gagal menutup sesi kasir.");
      }
    } finally {
      setLoading(false);
    }
  }

  if (loading && !session) {
    return <LoadingScreen label="Menyiapkan meja kasir..." />;
  }

  if (!session) {
    return (
      <div className="flex flex-col items-center justify-center py-12">
        <div className="w-full max-w-md rounded-lg border bg-white p-8 shadow-sm text-center">
          <h2 className="mb-4 text-2xl font-bold">Buka Sesi Kasir</h2>
          <p className="mb-6 text-gray-600">
            Anda belum memiliki sesi kasir aktif. Silakan buka sesi baru untuk memulai transaksi.
          </p>
          {error && (
            <div className="mb-4 rounded-md bg-red-50 p-3 text-sm text-red-700">
              {error}
            </div>
          )}
          <button
            onClick={() => void handleOpenSession()}
            disabled={loading || connectionStatus !== "online"}
            className="w-full rounded-md bg-blue-600 px-4 py-2 font-semibold text-white hover:bg-blue-700 disabled:opacity-50"
          >
            {loading ? "Membuka Sesi..." : "Buka Sesi Sekarang"}
          </button>
        </div>
      </div>
    );
  }

  return (
    <div className="space-y-6">
      <div className="flex items-center justify-between rounded-lg bg-blue-50 p-4 border border-blue-100">
        <div>
          <h2 className="text-lg font-bold text-blue-900">Sesi Kasir Aktif</h2>
          <p className="text-sm text-blue-700">
            ID Sesi: {session.session_id} | Epoch: {session.epoch}
          </p>
        </div>
        <div className="flex items-center space-x-4">
          <div className="text-right">
            <p className="text-xs text-blue-600">Berakhir pada:</p>
            <p className="font-mono text-sm font-bold text-blue-900">
              {new Date(session.expires_at).toLocaleString("id-ID")}
            </p>
          </div>
          <button
            onClick={() => void handleReleaseSession()}
            disabled={loading || connectionStatus !== "online"}
            className="rounded-md bg-red-600 px-3 py-1.5 text-xs font-semibold text-white hover:bg-red-700 disabled:opacity-50"
          >
            Tutup Sesi
          </button>
        </div>
      </div>

      {error && (
        <div className="rounded-md bg-red-50 p-3 text-sm text-red-700">
          {error}
        </div>
      )}

      <div className="rounded-lg border bg-white p-6 shadow-sm">
        <h3 className="mb-2 text-lg font-bold text-gray-900">Informasi POS</h3>
        <p className="text-sm text-gray-600">
          Fitur kasir (POS) akan tersedia setelah modul produk dan stok selesai.
        </p>
      </div>
    </div>
  );
}
