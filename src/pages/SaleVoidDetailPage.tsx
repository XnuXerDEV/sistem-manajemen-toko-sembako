import { useEffect, useMemo, useState } from "react";
import { Link, useNavigate, useParams } from "react-router-dom";
import { ArrowLeft } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { useCashierSession } from "../components/CashierSessionContext";
import { useCashierSessionGuard } from "../components/useCashierSessionGuard";
import { AccessDenied } from "../components/ui/AccessDenied";
import { Card } from "../components/ui/Card";
import { ErrorState } from "../components/ui/ErrorState";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  SaleReturnServiceError,
  saleVoidGet,
  type SaleVoidDetail,
} from "../services/saleReturnService";
import { formatDateTimeWIB, formatRupiah } from "../utils/formatters";
import { CashierSessionRequired } from "./ReceivablesPage";
import { errorMessage } from "./saleReturnShared";

type SessionParams = {
  cashierSessionId: string;
  epoch: number | string;
} | null;

export function SaleVoidDetailPage() {
  const { voidId = "" } = useParams();
  const { user } = useAuth();
  const isCashier = user?.role === "CASHIER";
  const { active } = useCashierSession();
  const cashierSession = useMemo<SessionParams>(
    () =>
      isCashier && active
        ? { cashierSessionId: active.sessionId, epoch: active.epoch }
        : null,
    [isCashier, active],
  );

  if (isCashier && !cashierSession) {
    return <CashierSessionRequired />;
  }
  return (
    <SaleVoidDetailContent
      voidId={voidId}
      cashierSession={cashierSession}
    />
  );
}

function SaleVoidDetailContent({
  voidId,
  cashierSession,
}: {
  voidId: string;
  cashierSession: SessionParams;
}) {
  const navigate = useNavigate();
  const handleSessionError = useCashierSessionGuard();
  const [detail, setDetail] = useState<SaleVoidDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [errorCode, setErrorCode] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

  const sessionId = cashierSession?.cashierSessionId ?? null;
  const sessionEpoch =
    cashierSession == null ? null : String(cashierSession.epoch);

  useEffect(() => {
    let active = true;
    if (voidId.trim() === "") {
      setDetail(null);
      setLoading(false);
      setError("ID pembatalan tidak valid.");
      setErrorCode(null);
      return;
    }
    setLoading(true);
    setError(null);
    setErrorCode(null);
    void saleVoidGet(voidId, cashierSession)
      .then((result) => {
        if (active) setDetail(result);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        if (handleSessionError(cause)) return;
        setDetail(null);
        setError(errorMessage(cause, "Gagal memuat detail pembatalan."));
        setErrorCode(
          cause instanceof SaleReturnServiceError ? (cause.code ?? null) : null,
        );
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
    // cashierSession dibandingkan lewat nilai primitifnya.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [voidId, reloadTick, sessionId, sessionEpoch, handleSessionError]);

  if (loading) {
    return (
      <div className="mx-auto max-w-4xl space-y-3">
        <Skeleton className="h-10 w-48" />
        <Skeleton className="h-24 w-full" />
        <Skeleton className="h-64 w-full" />
      </div>
    );
  }

  if (error) {
    if (errorCode === "AUTH2") {
      return (
        <AccessDenied
          description={error}
          onBack={() => navigate("/penjualan?tab=dibatalkan")}
        />
      );
    }
    return (
      <div className="mx-auto max-w-3xl space-y-4">
        <Card>
          <h1 className="mb-2 text-xl font-semibold text-on-surface">
            Detail Pembatalan
          </h1>
          <ErrorState
            description={error}
            onRetry={() => setReloadTick((value) => value + 1)}
            retryLabel="Coba lagi"
          />
        </Card>
      </div>
    );
  }

  if (!detail) return null;

  return (
    <section
      className="mx-auto max-w-4xl space-y-5"
      aria-labelledby="sale-void-detail-title"
    >
      <div>
        <Link
          to="/penjualan?tab=dibatalkan"
          className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
        >
          <ArrowLeft aria-hidden="true" size={17} />
          Kembali ke Daftar Dibatalkan
        </Link>
      </div>

      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h1
            id="sale-void-detail-title"
            className="text-2xl font-semibold text-on-surface"
          >
            Detail Pembatalan
          </h1>
          <p className="mt-1 font-mono text-sm font-semibold text-on-surface">
            {detail.voidNumber}
          </p>
        </div>
        <StatusBadge kind="error">Dibatalkan</StatusBadge>
      </div>

      <Card className="space-y-3">
        <dl className="grid gap-3 text-sm sm:grid-cols-2">
          <div>
            <dt className="text-xs text-on-surface-variant">Penjualan</dt>
            <dd className="mt-1">
              <Link
                to={`/penjualan/${detail.saleId}`}
                className="inline-flex min-h-11 items-center font-mono text-sm font-semibold text-primary underline-offset-2 hover:underline"
              >
                {detail.saleNumber}
              </Link>
            </dd>
          </div>
          <div>
            <dt className="text-xs text-on-surface-variant">
              Waktu penjualan
            </dt>
            <dd className="mt-1 tabular-nums text-on-surface">
              {formatDateTimeWIB(detail.soldAt)}
            </dd>
          </div>
          <div>
            <dt className="text-xs text-on-surface-variant">
              Dibatalkan pada
            </dt>
            <dd className="mt-1 tabular-nums text-on-surface">
              {formatDateTimeWIB(detail.voidedAt)}
            </dd>
          </div>
          <div>
            <dt className="text-xs text-on-surface-variant">Oleh</dt>
            <dd className="mt-1 text-on-surface">{detail.voidedByName}</dd>
          </div>
          <div>
            <dt className="text-xs text-on-surface-variant">
              Persetujuan
            </dt>
            <dd className="mt-1 text-on-surface">
              {detail.hasApproval ? "Dengan persetujuan" : "Tanpa persetujuan"}
            </dd>
          </div>
          <div className="sm:col-span-2">
            <dt className="text-xs text-on-surface-variant">Alasan</dt>
            <dd className="mt-1 text-on-surface">{detail.reason}</dd>
          </div>
        </dl>
      </Card>

      <Card className="space-y-2">
        <h2 className="text-lg font-semibold text-on-surface">
          Rincian yang Dikembalikan
        </h2>
        <dl className="space-y-2 text-sm">
          <div className="flex justify-between gap-3">
            <dt className="text-on-surface-variant">Total transaksi</dt>
            <dd className="font-semibold tabular-nums text-on-surface">
              {formatRupiah(detail.totalFinal)}
            </dd>
          </div>
          <div className="flex justify-between gap-3">
            <dt className="text-on-surface-variant">
              Tunai dikembalikan dari laci
            </dt>
            <dd className="tabular-nums text-on-surface">
              {formatRupiah(detail.cashRefund)}
            </dd>
          </div>
          <div className="flex justify-between gap-3">
            <dt className="text-on-surface-variant">
              QRIS dikembalikan (di luar laci)
            </dt>
            <dd className="tabular-nums text-on-surface">
              {formatRupiah(detail.nonCashRefundQris)}
            </dd>
          </div>
          <div className="flex justify-between gap-3">
            <dt className="text-on-surface-variant">
              Transfer dikembalikan (di luar laci)
            </dt>
            <dd className="tabular-nums text-on-surface">
              {formatRupiah(detail.nonCashRefundTransfer)}
            </dd>
          </div>
          <div className="flex justify-between gap-3">
            <dt className="text-on-surface-variant">Total non-tunai</dt>
            <dd className="tabular-nums text-on-surface">
              {formatRupiah(detail.nonCashRefund)}
            </dd>
          </div>
          <div className="flex justify-between gap-3">
            <dt className="text-on-surface-variant">Piutang dibatalkan</dt>
            <dd className="tabular-nums text-on-surface">
              {formatRupiah(detail.creditCancelled)}
            </dd>
          </div>
          <div className="flex justify-between gap-3">
            <dt className="text-on-surface-variant">Stok</dt>
            <dd className="text-on-surface">Stok kembali ke batch asal</dd>
          </div>
        </dl>
      </Card>
    </section>
  );
}
