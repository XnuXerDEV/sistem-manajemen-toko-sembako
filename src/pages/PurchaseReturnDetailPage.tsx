import { useEffect, useState } from "react";
import { Link, useNavigate, useParams } from "react-router-dom";
import { ArrowLeft, Info, Package } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { AccessDenied } from "../components/ui/AccessDenied";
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
import {
  formatDateTimeWIB,
  formatQuantity,
  formatRupiah,
} from "../utils/formatters";
import { errorMessage } from "./saleReturnShared";

/**
 * Pembacaan detail retur supplier: OWNER dan ADMIN. Kasir ditolak (server
 * menolak AUTH2 pada `purchase_return_get`; UI menampilkan penolakan tanpa
 * memanggil layanan untuk kasir).
 */
export function PurchaseReturnDetailPage() {
  const { returnId = "" } = useParams();
  const { user } = useAuth();
  const navigate = useNavigate();
  const canRead = user?.role === "OWNER" || user?.role === "ADMIN";

  const [detail, setDetail] = useState<PurchaseReturnDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [errorCode, setErrorCode] = useState<string | null>(null);
  const [reload, setReload] = useState(0);

  useEffect(() => {
    let active = true;
    if (!canRead) {
      setLoading(false);
      return;
    }
    setLoading(true);
    setError(null);
    setErrorCode(null);
    void purchaseReturnGet(returnId)
      .then((result) => {
        if (active) setDetail(result);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        setDetail(null);
        setError(errorMessage(cause, "Gagal memuat detail retur supplier."));
        setErrorCode(
          cause instanceof PurchaseReturnServiceError
            ? (cause.code ?? null)
            : null,
        );
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [returnId, reload, canRead]);

  if (!canRead) {
    return (
      <AccessDenied
        description="Hanya Owner atau Admin yang dapat melihat retur supplier."
        onBack={() => navigate("/")}
      />
    );
  }

  if (loading) {
    return (
      <section
        className="mx-auto max-w-5xl space-y-3"
        role="status"
        aria-label="Memuat detail retur supplier"
      >
        <Skeleton className="h-10 w-64" />
        <Skeleton className="h-32 w-full" />
        <Skeleton className="h-48 w-full" />
      </section>
    );
  }

  if (error) {
    if (errorCode === "AUTH2") {
      return (
        <AccessDenied
          description={error}
          onBack={() => navigate("/pembelian/retur")}
        />
      );
    }
    return (
      <section className="mx-auto max-w-5xl">
        <ErrorState
          description={error}
          onRetry={() => setReload((value) => value + 1)}
          retryLabel="Coba lagi"
        />
      </section>
    );
  }

  if (!detail) return null;

  return (
    <section
      className="mx-auto max-w-5xl space-y-5"
      aria-labelledby="purchase-return-detail-title"
    >
      <div>
        <Link
          to={`/pembelian/${detail.purchaseId}`}
          className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
        >
          <ArrowLeft aria-hidden="true" size={17} />
          Kembali ke Detail Pembelian
        </Link>
      </div>

      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="min-w-0">
          <h1
            id="purchase-return-detail-title"
            className="text-2xl font-semibold text-on-surface"
          >
            Retur ke Supplier
          </h1>
          <p className="mt-1 font-mono text-xs font-semibold text-on-surface">
            {detail.returnNumber}
          </p>
          <p className="mt-1 text-sm text-on-surface-variant tabular-nums">
            {formatDateTimeWIB(detail.returnedAt)} · Pembelian{" "}
            <span className="font-mono text-xs font-semibold text-on-surface">
              {detail.docNumber}
            </span>
          </p>
        </div>
        <StatusBadge kind={detail.isFullReturn ? "success" : "neutral"}>
          {detail.isFullReturn ? "Retur Penuh" : "Retur Sebagian"}
        </StatusBadge>
      </div>

      <Card className="grid gap-3 text-sm sm:grid-cols-2">
        <div className="min-w-0">
          <p className="text-xs text-on-surface-variant">Pembelian</p>
          <p className="mt-1 font-mono text-xs font-semibold text-on-surface">
            {detail.docNumber}
          </p>
        </div>
        <div className="min-w-0">
          <p className="text-xs text-on-surface-variant">Dibuat oleh</p>
          <p className="mt-1 break-all text-on-surface">{detail.returnedBy}</p>
        </div>
        <div className="min-w-0 sm:col-span-2">
          <p className="text-xs text-on-surface-variant">Alasan</p>
          <p className="mt-1 whitespace-pre-wrap break-words text-on-surface">
            {detail.reason}
          </p>
        </div>
      </Card>

      <Card className="space-y-3">
        <h2 className="text-lg font-semibold text-on-surface">
          Ringkasan Nilai
        </h2>
        <dl className="space-y-2 text-sm">
          <div className="flex justify-between gap-3">
            <dt className="text-on-surface-variant">Nilai retur</dt>
            <dd className="font-semibold tabular-nums text-on-surface">
              {formatRupiah(detail.totalValue)}
            </dd>
          </div>
          <div className="flex justify-between gap-3">
            <dt className="text-on-surface-variant">
              Mengurangi utang ke supplier
            </dt>
            <dd className="tabular-nums text-on-surface">
              {formatRupiah(detail.payableReduction)}
            </dd>
          </div>
          <div className="flex justify-between gap-3 font-semibold text-primary">
            <dt>Uang kembali dari supplier (transfer)</dt>
            <dd className="tabular-nums">
              {formatRupiah(detail.refundReceived)}
            </dd>
          </div>
        </dl>
        <p className="flex items-start gap-2 border-t border-outline-variant pt-3 text-xs text-on-surface-variant">
          <Info aria-hidden="true" className="mt-0.5 shrink-0" size={16} />
          Dicatat saja, tidak menyentuh laci kas. Terima uangnya lewat rekening.
        </p>
      </Card>

      <Card className="space-y-4">
        <div className="flex items-center gap-2">
          <Package aria-hidden="true" className="text-primary" size={20} />
          <h2 className="text-lg font-semibold text-on-surface">
            Barang yang Dikembalikan
          </h2>
        </div>
        {detail.items.length === 0 ? (
          <EmptyState
            title="Tidak ada barang"
            description="Tidak ada item retur yang dicatat."
          />
        ) : (
          <div className="overflow-hidden rounded-md border border-outline-variant">
            <table className="block w-full border-collapse text-left text-sm md:table">
              <thead className="hidden bg-surface-container-low text-xs text-on-surface-variant md:table-header-group">
                <tr>
                  <th
                    scope="col"
                    className="border-b border-outline-variant px-4 py-3 font-medium"
                  >
                    Produk &amp; Satuan
                  </th>
                  <th
                    scope="col"
                    className="border-b border-l border-outline-variant px-4 py-3 font-medium"
                  >
                    Batch
                  </th>
                  <th
                    scope="col"
                    className="border-b border-l border-outline-variant px-4 py-3 text-right font-medium"
                  >
                    Jumlah Retur
                  </th>
                  <th
                    scope="col"
                    className="border-b border-l border-outline-variant px-4 py-3 text-right font-medium"
                  >
                    Jumlah Dasar
                  </th>
                  <th
                    scope="col"
                    className="border-b border-l border-outline-variant px-4 py-3 text-right font-medium"
                  >
                    Nilai
                  </th>
                </tr>
              </thead>
              <tbody className="block md:table-row-group">
                {detail.items.map((item) => (
                  <tr
                    key={item.purchaseReturnItemId}
                    className="block border-b border-outline-variant last:border-b-0 md:table-row md:hover:bg-surface-container-low"
                  >
                    <td className="block px-4 py-3 align-top md:table-cell md:border-r md:border-outline-variant">
                      <p className="mb-1 text-xs font-medium text-on-surface-variant md:hidden">
                        Produk
                      </p>
                      <p className="font-medium text-on-surface">
                        {item.productName}
                      </p>
                      <p className="mt-1 text-xs text-on-surface-variant">
                        SKU{" "}
                        <span className="font-mono">{item.sku}</span> ·{" "}
                        {item.unitName} ({item.unitCode})
                      </p>
                    </td>
                    <td className="block px-4 py-3 align-top md:table-cell md:border-r md:border-outline-variant">
                      <p className="mb-1 text-xs font-medium text-on-surface-variant md:hidden">
                        Batch
                      </p>
                      <p className="font-mono text-xs text-on-surface">
                        {item.batchCode}
                      </p>
                    </td>
                    <td className="block px-4 py-3 align-top md:table-cell md:border-r md:border-outline-variant md:text-right">
                      <p className="mb-1 text-xs font-medium text-on-surface-variant md:hidden">
                        Jumlah retur
                      </p>
                      <p className="whitespace-nowrap tabular-nums text-on-surface">
                        {formatQuantity(item.quantity, item.unitCode)}
                      </p>
                    </td>
                    <td className="block px-4 py-3 align-top md:table-cell md:border-r md:border-outline-variant md:text-right">
                      <p className="mb-1 text-xs font-medium text-on-surface-variant md:hidden">
                        Jumlah dasar
                      </p>
                      <p className="whitespace-nowrap tabular-nums text-on-surface">
                        {formatQuantity(item.baseQuantity)}
                      </p>
                    </td>
                    <td className="block px-4 py-3 align-top md:table-cell md:text-right">
                      <p className="mb-1 text-xs font-medium text-on-surface-variant md:hidden">
                        Nilai
                      </p>
                      <p className="whitespace-nowrap font-semibold tabular-nums text-on-surface">
                        {formatRupiah(item.value)}
                      </p>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      {detail.allocations.length > 0 ? (
        <Card className="space-y-4">
          <h2 className="text-lg font-semibold text-on-surface">
            Alokasi Lokasi Stok
          </h2>
          <div className="overflow-x-auto rounded-md border border-outline-variant">
            <table className="w-full border-collapse text-left text-sm">
              <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                <tr>
                  {[
                    "Item Retur",
                    "Lokasi",
                    "Jumlah",
                    "Gerakan Stok",
                  ].map((heading) => (
                    <th
                      key={heading}
                      scope="col"
                      className="border-b border-outline-variant px-4 py-3 font-medium"
                    >
                      {heading}
                    </th>
                  ))}
                </tr>
              </thead>
              <tbody>
                {detail.allocations.map((alloc) => {
                  const sourceItem = detail.items.find(
                    (item) =>
                      item.purchaseReturnItemId === alloc.purchaseReturnItemId,
                  );
                  return (
                    <tr
                      key={alloc.purchaseReturnAllocationId}
                      className="border-b border-outline-variant last:border-b-0 hover:bg-surface-container-low"
                    >
                      <td className="px-4 py-3">
                        {sourceItem?.productName ?? alloc.purchaseReturnItemId}
                      </td>
                      <td className="break-all px-4 py-3 text-xs">
                        {alloc.locationId}
                      </td>
                      <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                        {formatQuantity(alloc.quantity)}
                      </td>
                      <td className="break-all px-4 py-3 text-xs">
                        {alloc.stockMovementId ?? "-"}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </Card>
      ) : null}

      <div className="flex flex-col-reverse gap-2 sm:flex-row">
        <Link
          to="/pembelian/retur"
          className="inline-flex min-h-11 items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
        >
          <ArrowLeft aria-hidden="true" size={17} />
          Daftar Retur
        </Link>
        <Link
          to="/pembelian"
          className="inline-flex min-h-11 items-center justify-center rounded-sm bg-primary px-4 font-semibold text-on-primary hover:bg-primary/90"
        >
          Daftar Pembelian
        </Link>
      </div>
    </section>
  );
}
