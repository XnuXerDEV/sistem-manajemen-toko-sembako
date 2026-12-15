import { useEffect, useState } from "react";
import { Link } from "react-router-dom";
import { Eye } from "lucide-react";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Skeleton } from "../components/ui/Skeleton";
import {
  listStockTransfers,
  StockServiceError,
  type StockTransferListItem,
} from "../services/stockService";
import { formatDateTimeWIB } from "../utils/formatters";

const PAGE_SIZE = 50;

export function directionLabel(direction: string): string {
  return direction === "WAREHOUSE_TO_STORE"
    ? "Gudang ke Toko"
    : direction === "STORE_TO_WAREHOUSE"
      ? "Toko ke Gudang"
      : direction;
}

function TransferCard({ item }: { item: StockTransferListItem }) {
  return (
    <Card className="space-y-3 p-4">
      <div className="flex items-start justify-between gap-3">
        <div>
          <h2 className="font-mono text-sm font-semibold text-on-surface">{item.docNumber}</h2>
          <p className="mt-1 text-xs text-on-surface-variant tabular-nums">
            {formatDateTimeWIB(item.createdAt)}
          </p>
        </div>
        <span className="text-sm font-medium">{directionLabel(item.direction)}</span>
      </div>
      <dl className="grid grid-cols-2 gap-3 border-t border-outline-variant pt-3 text-sm">
        <div>
          <dt className="text-xs text-on-surface-variant">Jumlah item</dt>
          <dd className="mt-1 tabular-nums">{item.itemCount}</dd>
        </div>
        <div>
          <dt className="text-xs text-on-surface-variant">Pelaksana</dt>
          <dd className="mt-1">{item.createdByName ?? "-"}</dd>
        </div>
        {item.requestNumber ? (
          <div>
            <dt className="text-xs text-on-surface-variant">Permintaan</dt>
            <dd className="mt-1 font-mono text-xs">{item.requestNumber}</dd>
          </div>
        ) : null}
      </dl>
      <Link
        to={`/stok/pindah/riwayat/${item.transferId}`}
        className="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
      >
        <Eye aria-hidden="true" size={17} />
        Detail
      </Link>
    </Card>
  );
}

export function StockTransferHistoryPage() {
  const [items, setItems] = useState<StockTransferListItem[]>([]);
  const [total, setTotal] = useState(0);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [offset, setOffset] = useState(0);
  const [reload, setReload] = useState(0);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void listStockTransfers({ limit: PAGE_SIZE, offset })
      .then((result) => {
        if (active) {
          setItems(result.items);
          setTotal(result.total);
        }
      })
      .catch((err: unknown) => {
        if (active) {
          setError(
            err instanceof StockServiceError ? err.message : "Gagal memuat riwayat pemindahan.",
          );
        }
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [offset, reload]);

  const hasPrevious = offset > 0;
  const canGoNext = offset + items.length < total;

  return (
    <section className="mx-auto max-w-6xl space-y-5" aria-labelledby="transfer-history-title">
      <div>
        <h1 id="transfer-history-title" className="text-2xl font-semibold text-on-surface">
          Riwayat Pemindahan
        </h1>
        <p className="mt-2 text-sm text-on-surface-variant">
          Dokumen pemindahan stok dari terbaru.
        </p>
      </div>

      {loading ? (
        <div className="space-y-3" role="status" aria-label="Memuat riwayat pemindahan">
          <Skeleton className="h-16 w-full" />
          <Skeleton className="h-24 w-full" />
          <Skeleton className="h-24 w-full" />
        </div>
      ) : error ? (
        <ErrorState description={error} onRetry={() => setReload((c) => c + 1)} />
      ) : items.length === 0 ? (
        <Card>
          <EmptyState
            title="Belum ada pemindahan"
            description="Riwayat pemindahan stok akan muncul di sini."
          />
        </Card>
      ) : (
        <>
          <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
            <table className="w-full border-collapse text-left text-sm">
              <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                <tr>
                  {["Nomor", "Tanggal", "Arah", "Jumlah item", "Pelaksana", "Permintaan", "Aksi"].map(
                    (heading) => (
                      <th key={heading} scope="col" className="px-4 py-3 font-medium">
                        {heading}
                      </th>
                    ),
                  )}
                </tr>
              </thead>
              <tbody className="divide-y divide-outline-variant">
                {items.map((item) => (
                  <tr key={item.transferId} className="hover:bg-surface-container-low">
                    <td className="whitespace-nowrap px-4 py-3 font-mono text-xs">{item.docNumber}</td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {formatDateTimeWIB(item.createdAt)}
                    </td>
                    <td className="px-4 py-3">{directionLabel(item.direction)}</td>
                    <td className="px-4 py-3 tabular-nums">{item.itemCount}</td>
                    <td className="px-4 py-3">{item.createdByName ?? "-"}</td>
                    <td className="px-4 py-3 font-mono text-xs">{item.requestNumber ?? "-"}</td>
                    <td className="px-4 py-2">
                      <Link
                        to={`/stok/pindah/riwayat/${item.transferId}`}
                        className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-3 text-sm font-semibold text-on-surface hover:bg-surface-container-low"
                      >
                        <Eye aria-hidden="true" size={17} />
                        Detail
                      </Link>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <div className="space-y-3 lg:hidden">
            {items.map((item) => (
              <TransferCard key={item.transferId} item={item} />
            ))}
          </div>

          <div className="flex items-center justify-between gap-3">
            <p className="text-sm text-on-surface-variant">
              Menampilkan {total === 0 ? 0 : offset + 1}–{offset + items.length} dari {total} pemindahan
            </p>
            <div className="flex gap-2">
              <Button
                variant="outlined"
                disabled={!hasPrevious || loading}
                onClick={() => setOffset((current) => Math.max(0, current - PAGE_SIZE))}
              >
                Sebelumnya
              </Button>
              <Button
                variant="outlined"
                disabled={!canGoNext || loading}
                onClick={() => setOffset((current) => current + PAGE_SIZE)}
              >
                Selanjutnya
              </Button>
            </div>
          </div>
        </>
      )}
    </section>
  );
}
