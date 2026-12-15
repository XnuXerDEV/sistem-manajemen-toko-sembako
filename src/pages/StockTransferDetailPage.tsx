import { useEffect, useState } from "react";
import { Link, useParams } from "react-router-dom";
import { ArrowLeft } from "lucide-react";
import { Card } from "../components/ui/Card";
import { ErrorState } from "../components/ui/ErrorState";
import { Skeleton } from "../components/ui/Skeleton";
import {
  getStockTransfer,
  StockServiceError,
  type StockTransferDetail,
} from "../services/stockService";
import { formatDateTimeWIB, formatQuantity, formatRupiah } from "../utils/formatters";
import { directionLabel } from "./StockTransferHistoryPage";

export function StockTransferDetailPage() {
  const { transferId = "" } = useParams();
  const [detail, setDetail] = useState<StockTransferDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [reload, setReload] = useState(0);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void getStockTransfer(transferId)
      .then((result) => {
        if (active) setDetail(result);
      })
      .catch((err: unknown) => {
        if (active) {
          setError(
            err instanceof StockServiceError ? err.message : "Gagal memuat detail pemindahan.",
          );
        }
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [transferId, reload]);

  if (loading) {
    return (
      <section className="mx-auto max-w-5xl space-y-3" role="status" aria-label="Memuat detail pemindahan">
        <Skeleton className="h-10 w-64" />
        <Skeleton className="h-32 w-full" />
        <Skeleton className="h-40 w-full" />
      </section>
    );
  }

  if (error || !detail) {
    return (
      <section className="mx-auto max-w-5xl">
        <ErrorState
          description={error ?? "Pemindahan tidak ditemukan."}
          onRetry={() => setReload((c) => c + 1)}
        />
      </section>
    );
  }

  return (
    <section className="mx-auto max-w-5xl space-y-5" aria-labelledby="transfer-detail-title">
      <Link
        to="/stok/pindah/riwayat"
        className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
      >
        <ArrowLeft aria-hidden="true" size={17} />
        Kembali ke riwayat
      </Link>

      <div>
        <h1 id="transfer-detail-title" className="font-mono text-2xl font-semibold text-on-surface">
          {detail.docNumber}
        </h1>
        <p className="mt-1 text-sm text-on-surface-variant tabular-nums">
          {formatDateTimeWIB(detail.createdAt)}
        </p>
      </div>

      <Card className="grid gap-3 p-4 text-sm sm:grid-cols-2 sm:p-5">
        <div>
          <p className="text-xs text-on-surface-variant">Arah</p>
          <p className="mt-1 font-semibold">{directionLabel(detail.direction)}</p>
        </div>
        <div>
          <p className="text-xs text-on-surface-variant">Pelaksana</p>
          <p className="mt-1 font-semibold">{detail.createdByName ?? "-"}</p>
        </div>
        <div>
          <p className="text-xs text-on-surface-variant">Dari</p>
          <p className="mt-1">{detail.fromLocationName}</p>
        </div>
        <div>
          <p className="text-xs text-on-surface-variant">Ke</p>
          <p className="mt-1">{detail.toLocationName}</p>
        </div>
        {detail.requestNumber ? (
          <div>
            <p className="text-xs text-on-surface-variant">Nomor permintaan</p>
            <p className="mt-1 font-mono text-xs">{detail.requestNumber}</p>
          </div>
        ) : null}
        {detail.note ? (
          <div>
            <p className="text-xs text-on-surface-variant">Catatan</p>
            <p className="mt-1">{detail.note}</p>
          </div>
        ) : null}
      </Card>

      <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
        <table className="w-full border-collapse text-left text-sm">
          <thead className="bg-surface-container-low text-xs text-on-surface-variant">
            <tr>
              {["Produk", "Batch", "Kuantitas", "HPP"].map((heading) => (
                <th key={heading} scope="col" className="px-4 py-3 font-medium">
                  {heading}
                </th>
              ))}
            </tr>
          </thead>
          <tbody className="divide-y divide-outline-variant">
            {detail.items.flatMap((item) =>
              item.allocations.map((alloc) => (
                <tr key={alloc.allocationId ?? `${item.transferItemId}-${alloc.batchId}`}>
                  <td className="px-4 py-3">
                    <div className="font-medium">{item.productName}</div>
                    <div className="font-mono text-xs text-on-surface-variant">{item.sku}</div>
                  </td>
                  <td className="whitespace-nowrap px-4 py-3 font-mono text-xs">{alloc.batchCode}</td>
                  <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                    {formatQuantity(alloc.quantity)}
                  </td>
                  <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                    {formatRupiah(alloc.unitCost)}
                  </td>
                </tr>
              )),
            )}
          </tbody>
        </table>
      </div>

      <div className="space-y-3 lg:hidden">
        {detail.items.map((item) => (
          <Card key={item.transferItemId} className="space-y-2 p-4 text-sm">
            <h2 className="font-semibold text-on-surface">{item.productName}</h2>
            <p className="font-mono text-xs text-on-surface-variant">{item.sku}</p>
            <ul className="space-y-1 border-t border-outline-variant pt-2">
              {item.allocations.map((alloc) => (
                <li
                  key={alloc.allocationId ?? alloc.batchId}
                  className="flex flex-wrap gap-x-2 tabular-nums"
                >
                  <span className="font-mono">{alloc.batchCode}</span>
                  <span>{formatQuantity(alloc.quantity)}</span>
                  <span>{formatRupiah(alloc.unitCost)}</span>
                </li>
              ))}
            </ul>
          </Card>
        ))}
      </div>
    </section>
  );
}
