import { useEffect, useState } from "react";
import { Link, useParams } from "react-router-dom";
import { ArrowLeft } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { CashierNav } from "../components/CashierNav";
import { useCashierSessionGuard } from "../components/useCashierSessionGuard";
import { Card } from "../components/ui/Card";
import { ErrorState } from "../components/ui/ErrorState";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  saleGet,
  SaleServiceError,
  type SaleDetail,
} from "../services/saleService";
import {
  formatDateTimeWIB,
  formatQuantity,
  formatRupiah,
} from "../utils/formatters";

function errorMessage(error: unknown, fallback: string): string {
  if (error instanceof Error && error.message.trim() !== "") {
    return error.message;
  }
  return fallback;
}

function isPositiveMoney(value: string | null | undefined): boolean {
  return Boolean(value && /^\d+$/.test(value) && BigInt(value) > 0n);
}

function formatSignedRupiah(value: string): string {
  if (isPositiveMoney(value)) return `+${formatRupiah(value)}`;
  return formatRupiah(value);
}

function formatDiscount(value: string): string {
  if (isPositiveMoney(value)) return `-${formatRupiah(value)}`;
  return formatRupiah(value);
}

function methodLabel(method: string): string {
  if (method === "CASH") return "Tunai";
  if (method === "QRIS") return "QRIS";
  if (method === "TRANSFER") return "Transfer";
  if (method === "CREDIT") return "Kredit";
  return method;
}

function priceSourceLabel(source: string): string {
  if (source === "NORMAL") return "Normal";
  if (source === "WHOLESALE") return "Grosir";
  if (source === "CUSTOMER") return "Harga Pelanggan";
  return source;
}

export function SaleDetailPage() {
  const { saleId = "" } = useParams();
  const { user } = useAuth();
  const isCashier = user?.role === "CASHIER";
  const handleSessionError = useCashierSessionGuard();

  const [detail, setDetail] = useState<SaleDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [errorCode, setErrorCode] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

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
        setErrorCode(cause instanceof SaleServiceError ? (cause.code ?? null) : null);
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [saleId, reloadTick, handleSessionError]);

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
            />
          </Card>
        )
      ) : detail ? (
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
                {detail.hasDiscount ? (
                  <StatusBadge kind="success">Diskon disetujui</StatusBadge>
                ) : null}
                {detail.hasBelowCost ? (
                  <StatusBadge kind="warning">Di bawah modal</StatusBadge>
                ) : null}
              </div>
            </div>
            <dl className="grid gap-3 border-t border-outline-variant pt-3 text-sm sm:grid-cols-3">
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
              {!isCashier ? (
                <div>
                  <dt className="text-xs text-on-surface-variant">
                    Total Laba Kotor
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

          <Card className="space-y-3">
            <h2 className="text-lg font-semibold text-on-surface">Item</h2>
            <ul role="list" className="divide-y divide-outline-variant">
              {detail.lines.map((line) => (
                <li key={`${line.lineNo}-${line.productId}`} className="space-y-3 py-4 first:pt-0 last:pb-0">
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
        </>
      ) : null}
    </section>
  );
}
