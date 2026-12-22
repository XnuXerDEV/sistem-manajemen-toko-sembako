import { useEffect, useState } from "react";
import { Link, useParams } from "react-router-dom";
import { ArrowLeft } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  PurchaseReturnServiceError,
  purchaseReturnGet,
  type PurchaseReturnDetail,
} from "../services/purchaseReturnService";
import { formatDateTimeWIB, formatQuantity, formatRupiah } from "../utils/formatters";
import { CashierSessionRequired } from "./ReceivablesPage";

export function PurchaseReturnDetailPage() {
  const { returnId = "" } = useParams();
  const { user } = useAuth();
  const isOwner = user?.role === "OWNER";
  const isAdmin = user?.role === "ADMIN";
  const canWrite = isOwner || isAdmin;

  if (!canWrite) {
    return <CashierSessionRequired />;
  }

  const [detail, setDetail] = useState<PurchaseReturnDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [reload, setReload] = useState(0);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void purchaseReturnGet(returnId)
      .then((result) => {
        if (active) setDetail(result);
      })
      .catch((err: unknown) => {
        if (active) {
          setError(
            err instanceof PurchaseReturnServiceError
              ? err.message
              : "Gagal memuat detail retur supplier.",
          );
        }
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [returnId, reload]);

  if (loading) {
    return (
      <section className="mx-auto max-w-5xl space-y-3" role="status" aria-label="Memuat detail retur supplier">
        <Skeleton className="h-10 w-64" />
        <Skeleton className="h-32 w-full" />
        <Skeleton className="h-48 w-full" />
      </section>
    );
  }

  if (error) {
    return (
      <section className="mx-auto max-w-5xl">
        <ErrorState
          description={error}
          onRetry={() => setReload((c) => c + 1)}
        />
      </section>
    );
  }

  if (!detail) return null;

  return (
    <section className="mx-auto max-w-5xl space-y-5" aria-labelledby="purchase-return-detail-title">
      <Link
        to={`/pembelian/${detail.purchaseId}`}
        className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
      >
        <ArrowLeft aria-hidden="true" size={17} />
        Kembali ke Detail Pembelian
      </Link>

      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h1 id="purchase-return-detail-title" className="font-mono text-2xl font-semibold text-on-surface">
            {detail.returnNumber}
          </h1>
          <p className="mt-1 text-sm text-on-surface-variant tabular-nums">
            {formatDateTimeWIB(detail.returnedAt)}
          </p>
        </div>
        <StatusBadge kind={
          detail.isFullReturn ? "success" : "neutral"
        }>
          {detail.isFullReturn ? "Retur Penuh" : "Retur Sebagian"}
        </StatusBadge>
      </div>

      <Card className="grid gap-3 p-4 text-sm sm:grid-cols-2 sm:p-5">
        <div>
          <p className="text-xs text-on-surface-variant">Pembelian</p>
          <p className="mt-1 font-mono text-sm font-semibold text-on-surface">
            {detail.docNumber}
          </p>
        </div>
        <div>
          <p className="text-xs text-on-surface-variant">Dibuat oleh</p>
          <p className="mt-1 text-on-surface">{detail.returnedBy}</p>
        </div>
        <div className="sm:col-span-2">
          <p className="text-xs text-on-surface-variant">Alasan</p>
          <p className="mt-1 text-on-surface">{detail.reason}</p>
        </div>
      </Card>

      <Card className="space-y-2 p-4 text-sm sm:p-5">
        <h2 className="font-semibold text-on-surface">Ringkasan Nilai</h2>
        <dl className="grid gap-2 tabular-nums sm:grid-cols-2">
          <div className="flex justify-between">
            <dt className="text-on-surface-variant">Nilai retur</dt>
            <dd className="font-semibold text-on-surface">
              {formatRupiah(detail.totalValue)}
            </dd>
          </div>
          <div className="flex justify-between">
            <dt className="text-on-surface-variant">Mengurangi utang</dt>
            <dd className="font-semibold text-on-surface">
              {formatRupiah(detail.payableReduction)}
            </dd>
          </div>
          <div className="flex justify-between text-primary">
            <dt className="text-on-surface-variant">Uang kembali (transfer)</dt>
            <dd className="font-semibold text-on-surface">
              {formatRupiah(detail.refundReceived)}
            </dd>
          </div>
        </dl>
        <p className="text-xs text-on-surface-variant mt-2">
          Dicatat saja, tidak menyentuh laci kas. Terima uangnya lewat rekening.
        </p>
      </Card>

      <Card className="space-y-3 p-4 text-sm sm:p-5">
        <h2 className="font-semibold text-on-surface">Barang yang Dikembalikan</h2>
        {detail.items.length === 0 ? (
          <EmptyState title="Tidak ada barang" description="Tidak ada item retur yang dicatat." />
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full border-collapse text-left text-sm">
              <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                <tr>
                  {[
                    "Produk",
                    "Batch",
                    "Jumlah Retur",
                    "Jumlah Dasar",
                    "Nilai",
                  ].map((heading) => (
                    <th key={heading} scope="col" className="px-4 py-3 font-medium">
                      {heading}
                    </th>
                  ))}
                </tr>
              </thead>
              <tbody className="divide-y divide-outline-variant">
                {detail.items.map((item) => (
                  <tr key={item.purchaseReturnItemId} className="hover:bg-surface-container-low">
                    <td className="px-4 py-3">
                      <div className="font-medium">{item.productId.slice(0, 8)}</div>
                    </td>
                    <td className="px-4 py-3">{item.batchId.slice(0, 8)}</td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {formatQuantity(item.quantity)}
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {formatQuantity(item.baseQuantity)}
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 font-semibold tabular-nums">
                      {formatRupiah(item.value)}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      {detail.allocations.length > 0 ? (
        <Card className="space-y-3 p-4 text-sm sm:p-5">
          <h2 className="font-semibold text-on-surface">Alokasi Lokasi Stok</h2>
          <div className="overflow-x-auto">
            <table className="w-full border-collapse text-left text-sm">
              <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                <tr>
                  {[
                    "Item Retur",
                    "Lokasi",
                    "Jumlah",
                    "Gerakan Stok",
                  ].map((heading) => (
                    <th key={heading} scope="col" className="px-4 py-3 font-medium">
                      {heading}
                    </th>
                  ))}
                </tr>
              </thead>
              <tbody className="divide-y divide-outline-variant">
                {detail.allocations.map((alloc) => (
                  <tr key={alloc.purchaseReturnAllocationId} className="hover:bg-surface-container-low">
                    <td className="px-4 py-3">{alloc.purchaseReturnItemId.slice(0, 8)}</td>
                    <td className="px-4 py-3">{alloc.locationId.slice(0, 8)}</td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {formatQuantity(alloc.quantity)}
                    </td>
                    <td className="px-4 py-3">
                      {alloc.stockMovementId ? alloc.stockMovementId.slice(0, 8) : "-"}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </Card>
      ) : null}

      <div className="flex gap-3">
        <Link
          to="/pembelian/retur"
          className="inline-flex min-h-11 items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
        >
          <ArrowLeft aria-hidden="true" size={17} />
          Daftar Retur
        </Link>
        <Link
          to="/pembelian"
          className="inline-flex min-h-11 items-center justify-center gap-2 rounded-sm bg-primary px-4 font-semibold text-on-primary hover:bg-primary/90"
        >
          Daftar Pembelian
        </Link>
      </div>
    </section>
  );
}
