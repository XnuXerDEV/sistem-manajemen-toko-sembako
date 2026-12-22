import { useEffect, useState } from "react";
import { useAuth } from "../auth/useAuth";
import {
  validateCashierSession,
  openCashierSession,
  releaseCashierSession,
  CashierSessionError,
} from "../services/cashierService";
import type { CashierSessionInfo } from "../services/cashierService";
import { LoadingScreen } from "../components/LoadingScreen";
import { useConnectionIndicator } from "../components/connectionContext";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { StatusBadge } from "../components/ui/StatusBadge";
import { formatDateTimeWIB } from "../utils/formatters";
import { PosPage } from "./PosPage";
import { useCashierSession } from "../components/CashierSessionContext";

/**
 * KasirPage: Halaman operasional kasir.
 * Menangani validasi sesi kasir global, pembukaan sesi, dan pelepasan sesi.
 */

export function KasirPage() {
  const { user } = useAuth();
  const isOwnerOrAdmin = user?.role === "OWNER" || user?.role === "ADMIN";
  const [session, setSession] = useState<CashierSessionInfo | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [errorCode, setErrorCode] = useState<string | null>(null);
  const { status: connectionStatus } = useConnectionIndicator();
  const { setActive: setActiveCashierSession } = useCashierSession();

  useEffect(() => {
    // OWNER/ADMIN tidak memakai sesi kasir perangkat; jangan panggil RPC
    // cashier_session_* sama sekali (backend menolak selain CASHIER).
    if (isOwnerOrAdmin) {
      setSession(null);
      setActiveCashierSession(null);
      setError(null);
      setErrorCode(null);
      setLoading(false);
      return;
    }
    void checkSession();
  }, [isOwnerOrAdmin]);

  async function checkSession() {
    setLoading(true);
    setError(null);
    setErrorCode(null);
    try {
      const activeSession = await validateCashierSession();
      setSession(activeSession);
      setActiveCashierSession({
        sessionId: activeSession.session_id,
        epoch: activeSession.epoch,
      });
    } catch (err) {
      setSession(null);
      setActiveCashierSession(null);
      if (err instanceof CashierSessionError) {
        if (
          err.info.kind !== "cashier-session-conflict" &&
          err.info.kind !== "cashier-session-expired"
        ) {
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
    setErrorCode(null);
    try {
      const newSession = await openCashierSession();
      setSession(newSession);
      setActiveCashierSession({
        sessionId: newSession.session_id,
        epoch: newSession.epoch,
      });
    } catch (err) {
      setSession(null);
      setActiveCashierSession(null);
      if (
        err instanceof CashierSessionError &&
        err.code &&
        err.info.kind !== "unexpected"
      ) {
        setErrorCode(err.code ?? null);
        setError(err.info.message);
      } else {
        setErrorCode(null);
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
      setActiveCashierSession(null);
    } catch (err) {
      setSession(null);
      setActiveCashierSession(null);
      if (err instanceof CashierSessionError) {
        setError(err.info.message);
      } else {
        setError("Gagal menutup sesi kasir.");
      }
    } finally {
      setLoading(false);
    }
  }

  if (isOwnerOrAdmin) {
    return <PosPage />;
  }

  if (loading && !session) {
    return <LoadingScreen label="Menyiapkan meja kasir..." />;
  }

  if (!session) {
    if (errorCode === "SES04") {
      return (
        <Card className="mx-auto max-w-xl border-warning/40">
          <div className="flex flex-col items-center py-6 text-center">
            <StatusBadge kind="warning" className="mb-4">
              Konflik sesi
            </StatusBadge>
            <h1 className="text-2xl font-semibold text-on-surface">
              Konflik Sesi Kasir
            </h1>
            <p className="mt-3 max-w-md text-sm leading-6 text-on-surface-variant">
              Sesi kasir sedang aktif di perangkat lain. Pemilik atau admin
              harus melakukan Force Takeover sebelum Anda membuka sesi baru.
            </p>
          </div>
        </Card>
      );
    }

    return (
      <Card className="mx-auto max-w-xl">
        <div className="flex flex-col items-center py-6 text-center">
          <StatusBadge kind="neutral" className="mb-4">
            Sesi belum aktif
          </StatusBadge>
          <h1 className="text-2xl font-semibold text-on-surface">
            Buka sesi kasir
          </h1>
          <p className="mt-3 max-w-md text-sm leading-6 text-on-surface-variant">
            Anda belum memiliki sesi kasir aktif. Silakan buka sesi baru untuk memulai transaksi.
          </p>
          {error && (
            <div
              role="alert"
              className="mt-5 w-full rounded-sm border border-error/30 bg-error-container p-3 text-left text-sm text-on-error-container"
            >
              {error}
            </div>
          )}
          <Button
            onClick={() => void handleOpenSession()}
            disabled={loading || connectionStatus !== "online"}
            className="mt-6 w-full"
          >
            {loading ? "Membuka Sesi..." : "Buka Sesi Sekarang"}
          </Button>
        </div>
      </Card>
    );
  }

  return (
    <div className="mx-auto max-w-5xl space-y-6">
      <Card>
        <div className="flex flex-col gap-5 sm:flex-row sm:items-start sm:justify-between">
          <div>
            <StatusBadge kind="success">Sesi kasir aktif</StatusBadge>
            <h1 className="mt-4 text-xl font-semibold text-on-surface">
              Meja kasir
            </h1>
            <p className="mt-2 font-mono text-xs tabular-nums text-on-surface-variant">
              ID sesi: {session.session_id} · Epoch: {session.epoch}
            </p>
          </div>
          <div className="flex items-center justify-between gap-4 sm:justify-end">
            <div className="sm:text-right">
              <p className="text-xs text-on-surface-variant">Berakhir pada</p>
              <p className="mt-1 font-mono text-sm font-medium tabular-nums text-on-surface">
                {formatDateTimeWIB(session.expires_at)}
              </p>
            </div>
            <Button
              variant="danger"
              onClick={() => void handleReleaseSession()}
              disabled={loading || connectionStatus !== "online"}
            >
              Tutup Sesi
            </Button>
          </div>
        </div>
      </Card>

      <PosPage />
    </div>
  );
}
