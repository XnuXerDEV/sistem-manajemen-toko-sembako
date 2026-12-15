import { useEffect, useState } from "react";
import { Link } from "react-router-dom";
import { Eye } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  listStockSummary,
  StockServiceError,
  type StockSummaryFilter,
  type StockSummaryItem,
} from "../services/stockService";
import { formatQuantity } from "../utils/formatters";

const PAGE_SIZE = 50;

type WarningFilter = Exclude<StockSummaryFilter, "ALL">;

const FILTERS: { key: WarningFilter; label: string }[] = [
  { key: "LOW", label: "Stok menipis" },
  { key: "EXPIRING", label: "Segera kedaluwarsa" },
  { key: "OUT", label: "Stok habis" },
];

function message(error: unknown, fallback: string): string {
  return error instanceof StockServiceError ? error.message : fallback;
}

function formatExpiry(value: string | null): string {
  if (!value) return "-";
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(value);
  return match ? `${match[3]}-${match[2]}-${match[1]}` : value;
}

export function StockWarningsPage() {
  const { user } = useAuth();
  const canSeeDetail = user?.role === "OWNER" || user?.role === "ADMIN";

  const [filter, setFilter] = useState<WarningFilter>("LOW");
  const [items, setItems] = useState<StockSummaryItem[]>([]);
  const [total, setTotal] = useState(0);
  const [counts, setCounts] = useState({ low: 0, expiring: 0, out: 0 });
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [offset, setOffset] = useState(0);
  const [reload, setReload] = useState(0);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void listStockSummary({ filter, limit: PAGE_SIZE, offset })
      .then((result) => {
        if (active) {
          setItems(result.items);
          setTotal(result.total);
          setCounts({
            low: result.counts.low,
            expiring: result.counts.expiring,
            out: result.counts.out,
          });
        }
      })
      .catch((err: unknown) => {
        if (active) setError(message(err, "Gagal memuat peringatan stok."));
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [filter, offset, reload]);

  const countFor = (key: WarningFilter) =>
    key === "LOW" ? counts.low : key === "EXPIRING" ? counts.expiring : counts.out;

  const hasPrevious = offset > 0;
  const canGoNext = offset + items.length < total;

  return (
    <section className="mx-auto max-w-6xl space-y-5" aria-labelledby="warnings-title">
      <div>
        <h1 id="warnings-title" className="text-2xl font-semibold text-on-surface">
          Peringatan Keadaan Stok
        </h1>
        <p className="mt-2 text-sm text-on-surface-variant">
          Produk yang stoknya menipis, segera kedaluwarsa, atau sudah habis.
        </p>
      </div>

      <div className="grid gap-3 sm:grid-cols-3" role="group" aria-label="Jenis peringatan">
        {FILTERS.map(({ key, label }) => {
          const selected = filter === key;
          return (
            <button
              key={key}
              type="button"
              aria-pressed={selected}
              onClick={() => {
                setFilter(key);
                setOffset(0);
              }}
              className={`min-h-11 rounded-sm border p-4 text-left ${
                selected
                  ? "border-primary bg-primary-container text-on-primary-container"
                  : "border-outline-variant bg-surface-container-lowest text-on-surface hover:bg-surface-container-low"
              }`}
            >
              <span className="block font-semibold">{label}</span>
              <span className="mt-1 block text-2xl font-semibold tabular-nums">
                {countFor(key)}
              </span>
              <span className="mt-1 block text-xs">produk</span>
            </button>
          );
        })}
      </div>

      {loading ? (
        <div className="space-y-3" role="status" aria-label="Memuat peringatan stok">
          <Skeleton className="h-16 w-full" />
          <Skeleton className="h-24 w-full" />
          <Skeleton className="h-24 w-full" />
        </div>
      ) : error ? (
        <ErrorState description={error} onRetry={() => setReload((c) => c + 1)} />
      ) : items.length === 0 ? (
        <Card>
          <EmptyState
            title="Tidak ada peringatan"
            description="Tidak ada produk pada kategori ini saat ini."
          />
        </Card>
      ) : (
        <>
          <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
            <table className="w-full border-collapse text-left text-sm">
              <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                <tr>
                  {["Nama", "SKU", "Gudang", "Toko", "Total", "Stok minimum", "Kedaluwarsa terdekat", ...(canSeeDetail ? ["Aksi"] : [])].map(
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
                  <tr key={item.productId} className="hover:bg-surface-container-low">
                    <td className="px-4 py-3 font-medium">{item.name}</td>
                    <td className="whitespace-nowrap px-4 py-3 font-mono text-xs">{item.sku}</td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {formatQuantity(item.warehouseQty, item.baseUnitCode)}
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {formatQuantity(item.storeQty, item.baseUnitCode)}
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 font-semibold tabular-nums">
                      {formatQuantity(item.totalQty, item.baseUnitCode)}
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {formatQuantity(item.minStock, item.baseUnitCode)}
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {formatExpiry(item.nearestExpiry)}
                    </td>
                    {canSeeDetail ? (
                      <td className="px-4 py-2">
                        <Link
                          to={`/stok/${item.productId}`}
                          className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-3 text-sm font-semibold text-on-surface hover:bg-surface-container-low"
                        >
                          <Eye aria-hidden="true" size={17} />
                          Detail
                        </Link>
                      </td>
                    ) : null}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <div className="space-y-3 lg:hidden">
            {items.map((item) => (
              <Card key={item.productId} className="space-y-3 p-4">
                <div className="flex items-start justify-between gap-3">
                  <div>
                    <h2 className="font-semibold text-on-surface">{item.name}</h2>
                    <p className="mt-1 font-mono text-xs text-on-surface-variant">{item.sku}</p>
                  </div>
                  <StatusBadge kind={filter === "OUT" ? "error" : "warning"}>
                    {FILTERS.find((f) => f.key === filter)?.label}
                  </StatusBadge>
                </div>
                <dl className="grid grid-cols-3 gap-3 border-t border-outline-variant pt-3 text-sm">
                  <div>
                    <dt className="text-xs text-on-surface-variant">Gudang</dt>
                    <dd className="mt-1 tabular-nums">{formatQuantity(item.warehouseQty, item.baseUnitCode)}</dd>
                  </div>
                  <div>
                    <dt className="text-xs text-on-surface-variant">Toko</dt>
                    <dd className="mt-1 tabular-nums">{formatQuantity(item.storeQty, item.baseUnitCode)}</dd>
                  </div>
                  <div>
                    <dt className="text-xs text-on-surface-variant">Total</dt>
                    <dd className="mt-1 font-semibold tabular-nums">{formatQuantity(item.totalQty, item.baseUnitCode)}</dd>
                  </div>
                  <div>
                    <dt className="text-xs text-on-surface-variant">Minimum</dt>
                    <dd className="mt-1 tabular-nums">{formatQuantity(item.minStock, item.baseUnitCode)}</dd>
                  </div>
                  <div>
                    <dt className="text-xs text-on-surface-variant">Kedaluwarsa terdekat</dt>
                    <dd className="mt-1 tabular-nums">{formatExpiry(item.nearestExpiry)}</dd>
                  </div>
                </dl>
                {canSeeDetail ? (
                  <Link
                    to={`/stok/${item.productId}`}
                    className="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
                  >
                    <Eye aria-hidden="true" size={17} />
                    Detail stok
                  </Link>
                ) : null}
              </Card>
            ))}
          </div>

          <div className="flex items-center justify-between gap-3">
            <p className="text-sm text-on-surface-variant">
              Menampilkan {total === 0 ? 0 : offset + 1}–{offset + items.length} dari {total} produk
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

      {canSeeDetail ? (
        <p className="text-sm text-on-surface-variant">
          Batch yang sudah kedaluwarsa, dalam karantina, atau rusak dapat dilihat per produk
          lewat tautan Detail pada daftar di atas.
        </p>
      ) : null}
    </section>
  );
}
