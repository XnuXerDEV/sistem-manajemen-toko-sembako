import { useEffect, useState } from "react";
import { Link, useParams } from "react-router-dom";
import { ArrowLeft } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { CashierNav } from "../components/CashierNav";
import { useCashierSession } from "../components/CashierSessionContext";
import type { CashierSessionParams } from "../services/saleReturnService";
import { useCashierSessionGuard } from "../components/useCashierSessionGuard";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { ErrorState } from "../components/ui/ErrorState";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge, type StatusBadgeKind } from "../components/ui/StatusBadge";
import {
  saleGet,
  SaleServiceError,
  type SaleDetail,
} from "../services/saleService";
import {
  SaleReturnServiceError,
  saleReturnList,
  saleReturnableGet,
  saleVoidPreview,
  type SaleReturnListPage,
} from "../services/saleReturnService";
import {
  formatDateTimeWIB,
  formatQuantity,
  formatRupiah,
} from "../utils/formatters";
import { isPositiveMoney, methodLabel } from "./saleReturnShared";
import { CashierSessionRequired } from "./ReceivablesPage";

function errorMessage(error: unknown, fallback: string): string {
  if (error instanceof Error && error.message.trim() !== "") {
    return error.message;
  }
  return fallback;
}

function formatSignedRupiah(value: string): string {
  if (isPositiveMoney(value)) return `+${formatRupiah(value)}`;
  return formatRupiah(value);
}

function formatDiscount(value: string): string {
  if (isPositiveMoney(value)) return `-${formatRupiah(value)}`;
  return formatRupiah(value);
}

function priceSourceLabel(source: string): string {
  if (source === "NORMAL") return "Normal";
  if (source === "WHOLESALE") return "Grosir";
  if (source === "CUSTOMER") return "Harga Pelanggan";
  return source;
}

function statusBadgeFor(detail: SaleDetail): {
  kind: StatusBadgeKind;
  label: string;
} {
  if (detail.status === "VOIDED") {
    return { kind: "error", label: "Dibatalkan" };
  }
  if (detail.returnStatus === "PARTIAL") {
    return { kind: "warning", label: "Retur sebagian" };
  }
  if (detail.returnStatus === "FULL") {
    return { kind: "warning", label: "Retur penuh" };
  }
  return { kind: "success", label: "Selesai" };
}

interface ActionState {
  loading: boolean;
  allowed: boolean;
  message: string | null;
}

const INITIAL_ACTION: ActionState = {
  loading: true,
  allowed: false,
  message: null,
};

function returnBlockedMessage(reasonCode: string | null): string {
  if (reasonCode === "RET03") {
    return "Penjualan sudah dibatalkan, tidak dapat diretur.";
  }
  if (reasonCode === "RET01") {
    return "Retur melewati batas 5 hari kalender sejak tanggal penjualan.";
  }
  return "Penjualan ini tidak dapat diretur.";
}

function voidBlockedMessage(reason: string | null): string {
  if (reason === "CSH03") return "Buka kas terlebih dahulu.";
  if (reason === "CSH02") return "Saldo kas laci tidak cukup.";
  return "Transaksi tidak dapat dibatalkan saat ini.";
}

export function SaleDetailPage() {
  const { saleId = "" } = useParams();
  const { user } = useAuth();
  const isCashier = user?.role === "CASHIER";
  const { active: activeSession } = useCashierSession();
  if (isCashier && !activeSession) {
    return <CashierSessionRequired />;
  }
  const cashierSession: CashierSessionParams | null =
    isCashier && activeSession
      ? {
          cashierSessionId: activeSession.sessionId,
          epoch: activeSession.epoch,
        }
      : null;
  return (
    <SaleDetailContent
      saleId={saleId}
      isCashier={isCashier}
      userId={user?.id ?? null}
      cashierSession={cashierSession}
    />
  );
}

function SaleDetailContent({
  saleId,
  isCashier,
  userId,
  cashierSession,
}: {
  saleId: string;
  isCashier: boolean;
  userId: string | null;
  cashierSession: CashierSessionParams | null;
}) {
  const handleSessionError = useCashierSessionGuard();
  const sessionId = cashierSession?.cashierSessionId ?? null;
  const sessionEpoch =
    cashierSession == null ? null : String(cashierSession.epoch);

  const [detail, setDetail] = useState<SaleDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [errorCode, setErrorCode] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

  const [returnsPage, setReturnsPage] = useState<SaleReturnListPage | null>(
    null,
  );
  const [returnsLoading, setReturnsLoading] = useState(true);
  const [returnsError, setReturnsError] = useState<string | null>(null);
  const [returnsReloadTick, setReturnsReloadTick] = useState(0);

  const [returnAction, setReturnAction] =
    useState<ActionState>(INITIAL_ACTION);
  const [voidAction, setVoidAction] = useState<ActionState>(INITIAL_ACTION);

  useEffect(() => {
    let active = true;
    if (saleId.trim() === "") {
      setDetail(null);
      setLoading(false);
      setError("ID penjualan tidak valid.");
      setErrorCode(null);
      return;
    }
    setLoading(true);
    setError(null);
    setErrorCode(null);
    void saleGet(saleId)
      .then((result) => {
        if (active) setDetail(result);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        if (handleSessionError(cause)) {
          setDetail(null);
          setError("Sesi kasir berakhir. Silakan mulai sesi kasir kembali.");
          setErrorCode("SES");
          return;
        }
        setDetail(null);
        setError(errorMessage(cause, "Gagal memuat detail penjualan."));
        setErrorCode(
          cause instanceof SaleServiceError ? (cause.code ?? null) : null,
        );
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [saleId, reloadTick, handleSessionError]);

  // Daftar retur terkait (sekaligus sumber total diretur & kerugian manajer).
  useEffect(() => {
    let active = true;
    if (saleId.trim() === "") {
      setReturnsPage(null);
      setReturnsLoading(false);
      setReturnsError(null);
      return;
    }
    setReturnsLoading(true);
    setReturnsError(null);
    void saleReturnList({
      saleId,
      limit: 50,
      offset: 0,
      cashierSession,
    })
      .then((result) => {
        if (active) setReturnsPage(result);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        if (handleSessionError(cause)) return;
        setReturnsPage(null);
        setReturnsError(errorMessage(cause, "Gagal memuat retur terkait."));
      })
      .finally(() => {
        if (active) setReturnsLoading(false);
      });
    return () => {
      active = false;
    };
    // cashierSession dibandingkan lewat nilai primitifnya.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [saleId, returnsReloadTick, sessionId, sessionEpoch, handleSessionError]);

  const showActions =
    detail !== null &&
    detail.status === "POSTED" &&
    (!isCashier || detail.cashierUserId === userId);

  // Ketersediaan tombol Retur & Batalkan dihitung server.
  useEffect(() => {
    let active = true;
    if (!detail || !showActions) {
      setReturnAction({
        loading: false,
        allowed: false,
        message: null,
      });
      setVoidAction({ loading: false, allowed: false, message: null });
      return;
    }
    setReturnAction(INITIAL_ACTION);
    setVoidAction(INITIAL_ACTION);
    const targetSaleId = detail.saleId;
    void saleReturnableGet(targetSaleId, cashierSession)
      .then((result) => {
        if (!active) return;
        if (!result.eligible) {
          setReturnAction({
            loading: false,
            allowed: false,
            message: returnBlockedMessage(result.reasonCode),
          });
          return;
        }
        const hasEligibleItem = result.items.some((item) => item.eligible);
        setReturnAction(
          hasEligibleItem
            ? { loading: false, allowed: true, message: null }
            : {
                loading: false,
                allowed: false,
                message: "Semua barang sudah diretur.",
              },
        );
      })
      .catch((cause: unknown) => {
        if (!active) return;
        if (handleSessionError(cause)) return;
        setReturnAction({
          loading: false,
          allowed: false,
          message: errorMessage(cause, "Retur tidak tersedia."),
        });
      });

    void saleVoidPreview(targetSaleId, cashierSession)
      .then((result) => {
        if (!active) return;
        setVoidAction(
          result.canVoid
            ? { loading: false, allowed: true, message: null }
            : {
                loading: false,
                allowed: false,
                message: voidBlockedMessage(result.reason),
              },
        );
      })
      .catch((cause: unknown) => {
        if (!active) return;
        if (handleSessionError(cause)) return;
        setVoidAction({
          loading: false,
          allowed: false,
          message:
            cause instanceof SaleReturnServiceError && cause.code === "SAL02"
              ? errorMessage(cause, "Transaksi tidak dapat dibatalkan.")
              : errorMessage(cause, "Transaksi tidak dapat dibatalkan."),
        });
      });

    return () => {
      active = false;
    };
    // cashierSession dibandingkan lewat nilai primitifnya.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [
    detail,
    showActions,
    saleId,
    sessionId,
    sessionEpoch,
    handleSessionError,
  ]);

  const returnItems = returnsPage?.items ?? [];
  const totalReturned = returnItems.reduce(
    (total, item) => total + BigInt(item.refundTotal),
    0n,
  );
  const totalLoss = !isCashier
    ? returnItems.reduce(
        (total, item) =>
          total +
          (item.lossAmount !== null && /^\d+$/.test(item.lossAmount)
            ? BigInt(item.lossAmount)
            : 0n),
        0n,
      )
    : 0n;

  const badge = detail ? statusBadgeFor(detail) : null;
  const totalCogs = !isCashier
    ? (detail?.lines ?? []).reduce(
        (total, line) =>
          total +
          (line.cogsAmount !== null && /^\d+$/.test(line.cogsAmount)
            ? BigInt(line.cogsAmount)
            : 0n),
        0n,
      )
    : 0n;

  return (
    <section
      className="mx-auto max-w-4xl space-y-5"
      aria-labelledby="sale-detail-title"
    >
      {isCashier ? <CashierNav /> : null}
      <div>
        <Link
          to="/penjualan"
          className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
        >
          <ArrowLeft aria-hidden="true" size={17} />
          Kembali ke Riwayat
        </Link>
      </div>

      {loading ? (
        <Card>
          <div
            role="status"
            aria-label="Memuat detail penjualan"
            className="space-y-4"
          >
            <Skeleton lines={3} />
            <Skeleton lines={4} />
            <Skeleton lines={3} />
          </div>
        </Card>
      ) : error ? (
        errorCode === "AUTH2" || errorCode === "SES" ? (
          <Card>
            <div role="alert" className="space-y-3 text-center">
              <h1
                id="sale-detail-title"
                className="text-xl font-semibold text-on-surface"
              >
                Detail Penjualan Tidak Dapat Ditampilkan
              </h1>
              <p className="text-sm text-on-surface">{error}</p>
              <Link
                to="/penjualan"
                className="inline-flex min-h-11 items-center justify-center rounded-sm bg-primary px-4 font-semibold text-on-primary"
              >
                Kembali ke Riwayat
              </Link>
            </div>
          </Card>
        ) : (
          <Card>
            <h1
              id="sale-detail-title"
              className="mb-4 text-xl font-semibold text-on-surface"
            >
              Detail Penjualan
            </h1>
            <ErrorState
              description={error}
              onRetry={() => setReloadTick((value) => value + 1)}
              retryLabel="Coba lagi"
            />
          </Card>
        )
      ) : detail && badge ? (
        <>
          <div>
            <h1
              id="sale-detail-title"
              className="text-2xl font-semibold text-on-surface"
            >
              Detail Penjualan
            </h1>
            <p className="mt-1 font-mono text-sm font-semibold text-on-surface">
              {detail.saleNumber}
            </p>
          </div>

          {detail.status === "VOIDED" ? (
            <Card
              className="space-y-2 border-error/40 bg-error-container"
              role="region"
              aria-label="Pemberitahuan pembatalan"
            >
              <p className="text-sm font-bold tracking-wide text-on-error-container">
                DIBATALKAN
              </p>
              <p className="text-sm text-on-error-container">
                {detail.voidNumber ? (
                  <span className="font-mono font-semibold">
                    {detail.voidNumber}
                  </span>
                ) : null}
                {detail.voidedAt
                  ? ` · ${formatDateTimeWIB(detail.voidedAt)}`
                  : ""}
                {detail.voidedByName
                  ? ` · oleh ${detail.voidedByName}`
                  : ""}
                {detail.voidReason ? ` · alasan: ${detail.voidReason}` : ""}
              </p>
              <p className="text-xs text-on-error-container">
                Angka transaksi asli tetap tersimpan.
              </p>
            </Card>
          ) : null}

          <Card className="space-y-4">
            <div className="flex flex-wrap items-start justify-between gap-3">
              <div>
                <p className="font-mono text-sm font-semibold text-on-surface">
                  {detail.saleNumber}
                </p>
                <p className="mt-1 text-sm tabular-nums text-on-surface-variant">
                  {formatDateTimeWIB(detail.soldAt)}
                </p>
              </div>
              <div className="flex flex-wrap gap-2">
                <StatusBadge kind={badge.kind}>{badge.label}</StatusBadge>
                {detail.hasDiscount ? (
                  <StatusBadge kind="success">Diskon disetujui</StatusBadge>
                ) : null}
                {detail.hasBelowCost ? (
                  <StatusBadge kind="warning">Di bawah modal</StatusBadge>
                ) : null}
                {!isCashier && totalLoss > 0n ? (
                  <StatusBadge kind="error">
                    Barang tidak layak: kerugian {formatRupiah(totalLoss.toString())}
                  </StatusBadge>
                ) : null}
              </div>
            </div>
            <dl className="grid gap-3 border-t border-outline-variant pt-3 text-sm sm:grid-cols-3 lg:grid-cols-5">
              <div>
                <dt className="text-xs text-on-surface-variant">Kasir</dt>
                <dd className="mt-1 font-medium text-on-surface">
                  {detail.cashierUserName}
                </dd>
              </div>
              <div>
                <dt className="text-xs text-on-surface-variant">Pelanggan</dt>
                <dd className="mt-1 font-medium text-on-surface">
                  {detail.customerName ?? "Umum"}
                </dd>
              </div>
              <div>
                <dt className="text-xs text-on-surface-variant">
                  Total Diretur
                </dt>
                <dd className="mt-1 font-semibold tabular-nums text-on-surface">
                  {returnsPage ? formatRupiah(totalReturned.toString()) : "—"}
                </dd>
              </div>
              {!isCashier ? (
                <div>
                  <dt className="text-xs text-on-surface-variant">
                    HPP Penjualan (Tetap)
                  </dt>
                  <dd className="mt-1 tabular-nums text-on-surface">
                    {totalCogs > 0n
                      ? formatRupiah(totalCogs.toString())
                      : "—"}
                  </dd>
                </div>
              ) : null}
              {!isCashier ? (
                <div>
                  <dt className="text-xs text-on-surface-variant">
                    Laba Kotor (Tetap)
                  </dt>
                  <dd className="mt-1 font-semibold tabular-nums text-on-surface">
                    {detail.grossProfit !== null
                      ? formatRupiah(detail.grossProfit)
                      : "—"}
                  </dd>
                </div>
              ) : null}
            </dl>
          </Card>

          {showActions ? (
            <Card className="space-y-3">
              <h2 className="text-lg font-semibold text-on-surface">
                Tindakan
              </h2>
              <div className="grid gap-4 sm:grid-cols-2">
                <div className="space-y-1">
                  {returnAction.allowed && !returnAction.loading ? (
                    <Link
                      to={`/penjualan/${detail.saleId}/retur`}
                      className="inline-flex min-h-11 w-full items-center justify-center rounded-sm bg-primary px-4 font-semibold text-on-primary hover:bg-primary-container"
                    >
                      Retur Barang
                    </Link>
                  ) : (
                    <Button
                      variant="outlined"
                      className="w-full"
                      disabled
                    >
                      Retur Barang
                    </Button>
                  )}
                  {!returnAction.loading && returnAction.message ? (
                    <p className="text-xs text-on-surface-variant">
                      {returnAction.message}
                    </p>
                  ) : null}
                </div>
                <div className="space-y-1">
                  {voidAction.allowed && !voidAction.loading ? (
                    <Link
                      to={`/penjualan/${detail.saleId}/batal`}
                      className="inline-flex min-h-11 w-full items-center justify-center rounded-sm bg-error px-4 font-semibold text-on-error hover:opacity-90"
                    >
                      Batalkan Transaksi
                    </Link>
                  ) : (
                    <Button variant="outlined" className="w-full" disabled>
                      Batalkan Transaksi
                    </Button>
                  )}
                  {!voidAction.loading && voidAction.message ? (
                    <p className="text-xs text-on-surface-variant">
                      {voidAction.message}
                    </p>
                  ) : null}
                </div>
              </div>
            </Card>
          ) : null}

          <Card className="space-y-3">
            <h2 className="text-lg font-semibold text-on-surface">Item</h2>
            <ul role="list" className="divide-y divide-outline-variant">
              {detail.lines.map((line) => (
                <li
                  key={`${line.lineNo}-${line.productId}`}
                  className="space-y-3 py-4 first:pt-0 last:pb-0"
                >
                  <div className="flex flex-wrap items-start justify-between gap-2">
                    <div className="min-w-0">
                      <h3 className="font-semibold text-on-surface">
                        {line.productName}
                      </h3>
                      <p className="text-xs text-on-surface-variant">
                        {line.sku} · {formatQuantity(line.quantity)}
                      </p>
                    </div>
                    <div className="flex flex-wrap gap-2">
                      <StatusBadge kind="neutral">
                        {priceSourceLabel(line.priceSource)}
                      </StatusBadge>
                      {!isCashier && line.belowCost ? (
                        <StatusBadge kind="warning">Di bawah modal</StatusBadge>
                      ) : null}
                    </div>
                  </div>
                  <dl className="grid grid-cols-2 gap-3 text-sm sm:grid-cols-4">
                    <div>
                      <dt className="text-xs text-on-surface-variant">Harga</dt>
                      <dd className="mt-1 tabular-nums text-on-surface">
                        {formatRupiah(line.unitPrice)}
                      </dd>
                    </div>
                    <div>
                      <dt className="text-xs text-on-surface-variant">
                        Diskon
                      </dt>
                      <dd className="mt-1 tabular-nums text-on-surface">
                        {formatDiscount(line.discountAmount)}
                      </dd>
                    </div>
                    <div>
                      <dt className="text-xs text-on-surface-variant">
                        Total baris
                      </dt>
                      <dd className="mt-1 font-semibold tabular-nums text-on-surface">
                        {formatRupiah(line.lineNet)}
                      </dd>
                    </div>
                    <div>
                      <dt className="text-xs text-on-surface-variant">
                        Diretur
                      </dt>
                      <dd className="mt-1 tabular-nums text-on-surface">
                        {line.returnedQuantity !== "0"
                          ? formatQuantity(line.returnedQuantity)
                          : "—"}
                      </dd>
                    </div>
                    {!isCashier ? (
                      <div>
                        <dt className="text-xs text-on-surface-variant">
                          Modal Aktual (HPP FIFO)
                        </dt>
                        <dd className="mt-1 tabular-nums text-on-surface">
                          {line.cogsAmount !== null
                            ? formatRupiah(line.cogsAmount)
                            : "—"}
                        </dd>
                      </div>
                    ) : null}
                    {!isCashier ? (
                      <div>
                        <dt className="text-xs text-on-surface-variant">
                          Laba Kotor
                        </dt>
                        <dd className="mt-1 tabular-nums text-on-surface">
                          {line.grossProfit !== null
                            ? formatRupiah(line.grossProfit)
                            : "—"}
                        </dd>
                      </div>
                    ) : null}
                  </dl>
                  {!isCashier ? (
                    <div className="rounded-sm border border-outline-variant bg-surface-container-low p-3 text-sm">
                      <p className="text-xs font-semibold text-on-surface-variant">
                        Alokasi Batch
                      </p>
                      {line.allocations.length > 0 ? (
                        <ul className="mt-1 space-y-1">
                          {line.allocations.map((allocation) => (
                            <li
                              key={`${allocation.batchId}-${allocation.batchCode}`}
                              className="flex flex-wrap items-center gap-2"
                            >
                              <span className="font-mono text-xs font-semibold text-on-surface">
                                {allocation.batchCode}
                              </span>
                              <span className="tabular-nums text-on-surface-variant">
                                {formatQuantity(allocation.quantity)} @{" "}
                                {formatRupiah(allocation.unitCost)}
                              </span>
                            </li>
                          ))}
                        </ul>
                      ) : (
                        <p className="mt-1 text-on-surface-variant">—</p>
                      )}
                    </div>
                  ) : null}
                </li>
              ))}
            </ul>
          </Card>

          <Card className="space-y-3">
            <h2 className="text-lg font-semibold text-on-surface">
              Pembayaran
            </h2>
            {detail.payments.length > 0 ? (
              <ul role="list" className="flex flex-wrap gap-2 text-sm">
                {detail.payments.map((payment) => (
                  <li
                    key={payment.method}
                    className="inline-flex items-center gap-2 rounded-full bg-surface-container-high px-3 py-1"
                  >
                    <span className="font-medium text-on-surface">
                      {methodLabel(payment.method)}
                    </span>
                    <span className="tabular-nums text-on-surface-variant">
                      {formatRupiah(payment.amount)}
                    </span>
                  </li>
                ))}
              </ul>
            ) : (
              <p className="text-sm text-on-surface-variant">—</p>
            )}

            <dl className="space-y-2 border-t border-outline-variant pt-3 text-sm">
              <div className="flex justify-between gap-3">
                <dt className="text-on-surface-variant">Subtotal</dt>
                <dd className="tabular-nums text-on-surface">
                  {formatRupiah(detail.subtotal)}
                </dd>
              </div>
              <div className="flex justify-between gap-3">
                <dt className="text-on-surface-variant">Diskon</dt>
                <dd className="tabular-nums text-on-surface">
                  {formatDiscount(detail.discountTotal)}
                </dd>
              </div>
              <div className="flex justify-between gap-3">
                <dt className="text-on-surface-variant">
                  Total sebelum pembulatan
                </dt>
                <dd className="tabular-nums text-on-surface">
                  {formatRupiah(detail.totalExact)}
                </dd>
              </div>
              <div className="flex justify-between gap-3">
                <dt className="text-on-surface-variant">
                  Pembulatan (kelipatan Rp500)
                </dt>
                <dd className="tabular-nums text-on-surface">
                  {formatSignedRupiah(detail.roundingAmount)}
                </dd>
              </div>
              <div className="flex justify-between gap-3 font-semibold">
                <dt className="text-on-surface">Total akhir</dt>
                <dd className="tabular-nums text-on-surface">
                  {formatRupiah(detail.totalFinal)}
                </dd>
              </div>
              <div className="flex justify-between gap-3">
                <dt className="text-on-surface-variant">Uang diterima (Tunai)</dt>
                <dd className="tabular-nums text-on-surface">
                  {formatRupiah(detail.cashReceived)}
                </dd>
              </div>
              <div className="flex justify-between gap-3">
                <dt className="text-on-surface-variant">
                  Bagian tunai ditagihkan
                </dt>
                <dd className="tabular-nums text-on-surface">
                  {formatRupiah(detail.cashDue)}
                </dd>
              </div>
              <div className="flex justify-between gap-3">
                <dt className="text-on-surface-variant">Kembalian</dt>
                <dd className="tabular-nums text-on-surface">
                  {formatRupiah(detail.changeGiven)}
                </dd>
              </div>
              <div className="flex justify-between gap-3">
                <dt className="text-on-surface-variant">QRIS</dt>
                <dd className="tabular-nums text-on-surface">
                  {formatRupiah(detail.qrisAmount)}
                </dd>
              </div>
              <div className="flex justify-between gap-3">
                <dt className="text-on-surface-variant">Transfer</dt>
                <dd className="tabular-nums text-on-surface">
                  {formatRupiah(detail.transferAmount)}
                </dd>
              </div>
              <div className="flex justify-between gap-3">
                <dt className="text-on-surface-variant">Kredit</dt>
                <dd className="tabular-nums text-on-surface">
                  {formatRupiah(detail.creditAmount)}
                </dd>
              </div>
              {detail.receivableRemaining !== null ? (
                <div className="flex justify-between gap-3">
                  <dt className="text-on-surface-variant">
                    Piutang tersisa
                  </dt>
                  <dd className="font-semibold tabular-nums text-on-surface">
                    {formatRupiah(detail.receivableRemaining)}
                  </dd>
                </div>
              ) : null}
            </dl>
          </Card>

          <Card className="space-y-3">
            <h2 className="text-lg font-semibold text-on-surface">
              Retur Terkait
            </h2>
            {returnsLoading ? (
              <div role="status" aria-label="Memuat retur terkait">
                <Skeleton lines={2} />
              </div>
            ) : returnsError ? (
              <div
                role="alert"
                className="flex flex-wrap items-center justify-between gap-2 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
              >
                <span>{returnsError}</span>
                <Button
                  variant="outlined"
                  onClick={() =>
                    setReturnsReloadTick((value) => value + 1)
                  }
                >
                  Coba lagi
                </Button>
              </div>
            ) : returnItems.length === 0 ? (
              <p className="text-sm text-on-surface-variant">
                Belum ada retur untuk penjualan ini.
              </p>
            ) : (
              <ul role="list" className="divide-y divide-outline-variant">
                {returnItems.map((item) => (
                  <li
                    key={item.returnId}
                    className="flex flex-wrap items-start justify-between gap-2 py-3 first:pt-0 last:pb-0"
                  >
                    <div className="min-w-0">
                      <Link
                        to={`/penjualan/retur/${item.returnId}`}
                        className="inline-flex min-h-11 items-center font-mono text-sm font-semibold text-primary underline-offset-2 hover:underline"
                      >
                        {item.returnNumber}
                      </Link>
                      <p className="text-xs tabular-nums text-on-surface-variant">
                        {formatDateTimeWIB(item.returnedAt)} ·{" "}
                        {methodLabel(item.refundMethod)} · oleh{" "}
                        {item.returnedByName}
                      </p>
                      {!isCashier &&
                      item.lossAmount !== null &&
                      isPositiveMoney(item.lossAmount) ? (
                        <p className="text-xs font-semibold text-error">
                          Kerugian {formatRupiah(item.lossAmount)}
                        </p>
                      ) : null}
                    </div>
                    <span className="font-semibold tabular-nums text-on-surface">
                      {formatRupiah(item.refundTotal)}
                    </span>
                  </li>
                ))}
              </ul>
            )}
          </Card>
        </>
      ) : null}
    </section>
  );
}
