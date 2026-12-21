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
  isSaleReturnManagerItem,
  saleReturnGet,
  type SaleReturnDetail,
  type SaleReturnGetManagerItem,
} from "../services/saleReturnService";
import { isoToDisplayDate } from "../utils/dates";
import {
  formatDateTimeWIB,
  formatQuantity,
  formatRupiah,
} from "../utils/formatters";
import { CashierSessionRequired } from "./ReceivablesPage";
import {
  conditionLabel,
  errorMessage,
  methodLabel,
} from "./saleReturnShared";

type SessionParams = {
  cashierSessionId: string;
  epoch: number | string;
} | null;

const BATCH_STATUS_LABELS: Record<string, string> = {
  SELLABLE: "Layak jual",
  QUARANTINE: "Karantina",
  UNSELLABLE: "Tidak layak jual",
  EXPIRED: "Kedaluwarsa",
  DEPLETED: "Habis",
};

function batchStatusLabel(status: string): string {
  return BATCH_STATUS_LABELS[status] ?? status;
}

export function SaleReturnDetailPage() {
  const { returnId = "" } = useParams();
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
    <SaleReturnDetailContent
      returnId={returnId}
      isCashier={isCashier}
      cashierSession={cashierSession}
    />
  );
}

function SaleReturnDetailContent({
  returnId,
  isCashier,
  cashierSession,
}: {
  returnId: string;
  isCashier: boolean;
  cashierSession: SessionParams;
}) {
  const navigate = useNavigate();
  const handleSessionError = useCashierSessionGuard();
  const [detail, setDetail] = useState<SaleReturnDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [errorCode, setErrorCode] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

  const sessionId = cashierSession?.cashierSessionId ?? null;
  const sessionEpoch =
    cashierSession == null ? null : String(cashierSession.epoch);

  useEffect(() => {
    let active = true;
    if (returnId.trim() === "") {
      setDetail(null);
      setLoading(false);
      setError("ID retur tidak valid.");
      setErrorCode(null);
      return;
    }
    setLoading(true);
    setError(null);
    setErrorCode(null);
    void saleReturnGet(returnId, cashierSession)
      .then((result) => {
        if (active) setDetail(result);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        if (handleSessionError(cause)) return;
        setDetail(null);
        setError(errorMessage(cause, "Gagal memuat detail retur."));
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
  }, [returnId, reloadTick, sessionId, sessionEpoch, handleSessionError]);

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
          onBack={() => navigate("/penjualan?tab=retur")}
        />
      );
    }
    return (
      <div className="mx-auto max-w-3xl space-y-4">
        <Card>
          <h1 className="mb-2 text-xl font-semibold text-on-surface">
            Detail Retur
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

  const itemsTotal = detail.items.reduce(
    (total, item) => total + BigInt(item.refundAmount),
    0n,
  );

  return (
    <section
      className="mx-auto max-w-4xl space-y-5"
      aria-labelledby="sale-return-detail-title"
    >
      <div>
        <Link
          to="/penjualan?tab=retur"
          className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
        >
          <ArrowLeft aria-hidden="true" size={17} />
          Kembali ke Daftar Retur
        </Link>
      </div>

      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h1
            id="sale-return-detail-title"
            className="text-2xl font-semibold text-on-surface"
          >
            Detail Retur
          </h1>
          <p className="mt-1 font-mono text-sm font-semibold text-on-surface">
            {detail.returnNumber}
          </p>
        </div>
        <StatusBadge kind={detail.isFullReturn ? "success" : "warning"}>
          {detail.isFullReturn ? "Retur penuh" : "Retur sebagian"}
        </StatusBadge>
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
            <dt className="text-xs text-on-surface-variant">Waktu retur</dt>
            <dd className="mt-1 tabular-nums text-on-surface">
              {formatDateTimeWIB(detail.returnedAt)}
            </dd>
          </div>
          <div>
            <dt className="text-xs text-on-surface-variant">Oleh</dt>
            <dd className="mt-1 text-on-surface">{detail.returnedByName}</dd>
          </div>
          <div>
            <dt className="text-xs text-on-surface-variant">Metode</dt>
            <dd className="mt-1 text-on-surface">
              {methodLabel(detail.refundMethod)}
            </dd>
          </div>
          <div className="sm:col-span-2">
            <dt className="text-xs text-on-surface-variant">Alasan</dt>
            <dd className="mt-1 text-on-surface">{detail.reason}</dd>
          </div>
        </dl>
      </Card>

      <Card className="space-y-3">
        <h2 className="text-lg font-semibold text-on-surface">Barang Diretur</h2>
        <ul role="list" className="divide-y divide-outline-variant">
          {detail.items.map((item) => (
            <li key={item.saleItemId} className="space-y-3 py-3 first:pt-0 last:pb-0">
              <div className="flex flex-wrap items-start justify-between gap-2">
                <div className="min-w-0">
                  <h3 className="font-semibold text-on-surface">
                    {item.productName}
                  </h3>
                  <p className="text-xs text-on-surface-variant">
                    {formatQuantity(item.quantity)} ·{" "}
                    {conditionLabel(item.condition)}
                  </p>
                </div>
                <span className="font-semibold tabular-nums text-on-surface">
                  {formatRupiah(item.refundAmount)}
                </span>
              </div>
              {!isCashier && isSaleReturnManagerItem(item) ? (
                <ManagerItemDetails item={item} />
              ) : null}
            </li>
          ))}
        </ul>
      </Card>

      <Card className="space-y-2">
        <h2 className="text-lg font-semibold text-on-surface">Ringkasan</h2>
        <dl className="space-y-2 text-sm">
          <div className="flex justify-between gap-3">
            <dt className="text-on-surface-variant">Nilai barang diretur</dt>
            <dd className="tabular-nums text-on-surface">
              {formatRupiah(itemsTotal.toString())}
            </dd>
          </div>
          <div className="flex justify-between gap-3">
            <dt className="text-on-surface-variant">
              Pembulatan dikembalikan
            </dt>
            <dd className="tabular-nums text-on-surface">
              {formatRupiah(detail.roundingRefunded)}
            </dd>
          </div>
          <div className="flex justify-between gap-3 font-semibold">
            <dt className="text-on-surface">Total dikembalikan</dt>
            <dd className="tabular-nums text-on-surface">
              {formatRupiah(detail.refundTotal)}
            </dd>
          </div>
          <div className="flex justify-between gap-3">
            <dt className="text-on-surface-variant">Mengurangi piutang</dt>
            <dd className="tabular-nums text-on-surface">
              {formatRupiah(detail.creditReduction)}
            </dd>
          </div>
          <div className="flex justify-between gap-3">
            <dt className="text-on-surface-variant">
              Dibayar ke pelanggan
            </dt>
            <dd className="tabular-nums text-on-surface">
              {formatRupiah(detail.payoutAmount)}
            </dd>
          </div>
          {!isCashier && detail.lossAmount !== null ? (
            <div className="flex justify-between gap-3 border-t border-outline-variant pt-2 font-semibold text-error">
              <dt>Kerugian barang tidak layak</dt>
              <dd className="tabular-nums">
                {formatRupiah(detail.lossAmount)}
              </dd>
            </div>
          ) : null}
        </dl>
      </Card>
    </section>
  );
}

function ManagerItemDetails({ item }: { item: SaleReturnGetManagerItem }) {
  return (
    <div className="space-y-3 rounded-sm border border-outline-variant bg-surface-container-low p-3 text-sm">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <span className="text-xs font-semibold text-on-surface-variant">
          {item.sku} · {formatQuantity(item.baseQuantity)} satuan dasar
        </span>
        <span className="font-semibold tabular-nums text-error">
          Kerugian {formatRupiah(item.lossAmount)}
        </span>
      </div>
      <div>
        <p className="text-xs font-semibold text-on-surface-variant">
          Alokasi Batch
        </p>
        {item.allocations.length > 0 ? (
          <div className="mt-1 overflow-x-auto">
            <table className="w-full border-collapse text-left text-xs">
              <thead className="text-on-surface-variant">
                <tr>
                  <th scope="col" className="whitespace-nowrap px-2 py-1 font-medium">
                    Batch Asal
                  </th>
                  <th scope="col" className="whitespace-nowrap px-2 py-1 font-medium">
                    Batch Baru
                  </th>
                  <th scope="col" className="whitespace-nowrap px-2 py-1 font-medium">
                    Status
                  </th>
                  <th scope="col" className="whitespace-nowrap px-2 py-1 font-medium">
                    Jumlah
                  </th>
                  <th scope="col" className="whitespace-nowrap px-2 py-1 font-medium">
                    HPP/Unit
                  </th>
                  <th scope="col" className="whitespace-nowrap px-2 py-1 font-medium">
                    Kedaluwarsa
                  </th>
                </tr>
              </thead>
              <tbody className="divide-y divide-outline-variant">
                {item.allocations.map((allocation) => (
                  <tr key={allocation.saleBatchAllocationId}>
                    <td className="whitespace-nowrap px-2 py-1 font-mono font-semibold text-on-surface">
                      {allocation.originalBatchCode}
                    </td>
                    <td className="whitespace-nowrap px-2 py-1 font-mono text-on-surface">
                      {allocation.newBatchCode}
                    </td>
                    <td className="whitespace-nowrap px-2 py-1 text-on-surface">
                      {batchStatusLabel(allocation.newBatchStatus)}
                    </td>
                    <td className="whitespace-nowrap px-2 py-1 tabular-nums text-on-surface">
                      {formatQuantity(allocation.quantity)}
                    </td>
                    <td className="whitespace-nowrap px-2 py-1 tabular-nums text-on-surface">
                      {formatRupiah(allocation.unitCost)}
                    </td>
                    <td className="whitespace-nowrap px-2 py-1 tabular-nums text-on-surface">
                      {allocation.expiresAt
                        ? (isoToDisplayDate(allocation.expiresAt) ||
                          allocation.expiresAt)
                        : "—"}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : (
          <p className="mt-1 text-on-surface-variant">—</p>
        )}
      </div>
    </div>
  );
}
