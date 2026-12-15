import { useEffect, useState } from "react";
import { Link } from "react-router-dom";
import { Eye, Wallet } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { SearchBar } from "../components/ui/SearchBar";
import { SelectField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  listSupplierPayableSummary,
  PurchaseServiceError,
  type SupplierPayableSummaryItem,
  type SupplierPayableSummaryStatus,
} from "../services/purchaseService";
import { formatRupiah } from "../utils/formatters";
import { PurchaseTabs } from "./PurchaseTabs";

const PAGE_SIZE = 50;

function formatDate(value: string | null): string {
  if (!value) return "-";
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(value);
  return match ? `${match[3]}-${match[2]}-${match[1]}` : value;
}

function PayableCard({
  item,
  isAdmin,
}: {
  item: SupplierPayableSummaryItem;
  isAdmin: boolean;
}) {
  return (
    <Card className="space-y-3 p-4">
      <div className="flex items-start justify-between gap-3">
        <h2 className="font-semibold text-on-surface">{item.supplierName}</h2>
        {item.totalOutstanding !== "0" ? (
          <StatusBadge kind="warning">Berutang</StatusBadge>
        ) : (
          <StatusBadge kind="success">Lunas</StatusBadge>
        )}
      </div>
      <dl className="grid grid-cols-2 gap-3 border-t border-outline-variant pt-3 text-sm">
        <div>
          <dt className="text-xs text-on-surface-variant">Pembelian berutang</dt>
          <dd className="mt-1 tabular-nums">{item.openPurchaseCount}</dd>
        </div>
        <div>
          <dt className="text-xs text-on-surface-variant">Sisa utang</dt>
          <dd className="mt-1 font-semibold tabular-nums">
            {formatRupiah(item.totalOutstanding)}
          </dd>
        </div>
        <div>
          <dt className="text-xs text-on-surface-variant">Total pembelian</dt>
          <dd className="mt-1 tabular-nums">{formatRupiah(item.totalPurchaseAmount)}</dd>
        </div>
        <div>
          <dt className="text-xs text-on-surface-variant">Dibayar</dt>
          <dd className="mt-1 tabular-nums">{formatRupiah(item.totalPaid)}</dd>
        </div>
      </dl>
      <p className="text-xs text-on-surface-variant tabular-nums">
        Pembelian berutang tertua: {formatDate(item.oldestOpenDate)}
      </p>
      <div className="flex flex-wrap gap-2">
        <Link
          to={`/pembelian/utang/${item.supplierId}`}
          className="inline-flex min-h-11 flex-1 items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
        >
          <Eye aria-hidden="true" size={17} />
          Detail
        </Link>
        {isAdmin && item.totalOutstanding !== "0" ? (
          <Link
            to={`/pembelian/utang/${item.supplierId}`}
            className="inline-flex min-h-11 flex-1 items-center justify-center gap-2 rounded-sm bg-primary px-4 font-semibold text-on-primary hover:bg-primary/90"
          >
            <Wallet aria-hidden="true" size={17} />
            Bayar Utang
          </Link>
        ) : null}
      </div>
    </Card>
  );
}

export function SupplierPayablesPage() {
  const { user } = useAuth();
  const isAdmin = user?.role === "ADMIN";
  const isOwner = user?.role === "OWNER";

  const [items, setItems] = useState<SupplierPayableSummaryItem[]>([]);
  const [total, setTotal] = useState(0);
  const [totalOutstanding, setTotalOutstanding] = useState("0");
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [search, setSearch] = useState("");
  const [debouncedSearch, setDebouncedSearch] = useState("");
  const [status, setStatus] = useState<SupplierPayableSummaryStatus>("OPEN");
  const [offset, setOffset] = useState(0);
  const [reload, setReload] = useState(0);

  useEffect(() => {
    const timer = window.setTimeout(() => setDebouncedSearch(search.trim()), 300);
    return () => window.clearTimeout(timer);
  }, [search]);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void listSupplierPayableSummary({ search: debouncedSearch, status, limit: PAGE_SIZE, offset })
      .then((result) => {
        if (active) {
          setItems(result.items);
          setTotal(result.total);
          setTotalOutstanding(result.totals.totalOutstanding);
        }
      })
      .catch((err: unknown) => {
        if (active) {
          setError(
            err instanceof PurchaseServiceError
              ? err.message
              : "Gagal memuat ringkasan utang supplier.",
          );
        }
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [debouncedSearch, offset, reload, status]);

  const hasPrevious = offset > 0;
  const canGoNext = offset + items.length < total;

  return (
    <section className="mx-auto max-w-6xl space-y-5" aria-labelledby="payables-title">
      <PurchaseTabs active="payables" />

      <div className="flex flex-wrap items-start justify-between gap-4">
        <div>
          <div className="flex flex-wrap items-center gap-3">
            <h1 id="payables-title" className="text-2xl font-semibold text-on-surface">
              Utang Supplier
            </h1>
            {isOwner ? <StatusBadge kind="neutral">Hanya baca</StatusBadge> : null}
          </div>
          <p className="mt-2 text-sm text-on-surface-variant">
            Sisa utang ke supplier tetap yang belum lunas.
          </p>
        </div>
      </div>

      <Card className="p-4 sm:p-5">
        <p className="text-sm text-on-surface-variant">Total utang ke supplier</p>
        <p className="mt-1 text-2xl font-semibold tabular-nums text-on-surface">
          {formatRupiah(totalOutstanding)}
        </p>
      </Card>

      <Card className="grid gap-3 p-4 sm:grid-cols-[minmax(16rem,1fr)_12rem] sm:p-5">
        <SearchBar
          value={search}
          onChange={(value) => {
            setSearch(value);
            setOffset(0);
          }}
          label="Cari supplier berdasarkan nama"
          placeholder="Cari nama supplier"
        />
        <SelectField
          label="Tampilkan"
          value={status}
          onChange={(event) => {
            setStatus(event.target.value as SupplierPayableSummaryStatus);
            setOffset(0);
          }}
        >
          <option value="OPEN">Berutang</option>
          <option value="ALL">Semua supplier</option>
        </SelectField>
      </Card>

      {loading ? (
        <div className="space-y-3" role="status" aria-label="Memuat utang supplier">
          <Skeleton className="h-14 w-full" />
          <Skeleton className="h-24 w-full" />
          <Skeleton className="h-24 w-full" />
        </div>
      ) : error ? (
        <ErrorState description={error} onRetry={() => setReload((c) => c + 1)} />
      ) : items.length === 0 ? (
        <Card>
          <EmptyState
            title={
              status === "OPEN" && debouncedSearch === ""
                ? "Tidak ada utang supplier. Semua pembelian sudah lunas."
                : "Supplier tidak ditemukan"
            }
            description={
              status === "OPEN" && debouncedSearch === ""
                ? "Tidak ada sisa utang ke supplier tetap saat ini."
                : "Coba ubah kata pencarian atau filter."
            }
          />
        </Card>
      ) : (
        <>
          <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
            <table className="w-full border-collapse text-left text-sm">
              <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                <tr>
                  {["Supplier", "Jml pembelian berutang", "Total pembelian", "Dibayar", "Sisa utang", "Pembelian berutang tertua", "Aksi"].map(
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
                  <tr key={item.supplierId} className="hover:bg-surface-container-low">
                    <td className="px-4 py-3 font-medium">{item.supplierName}</td>
                    <td className="px-4 py-3 tabular-nums">{item.openPurchaseCount}</td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {formatRupiah(item.totalPurchaseAmount)}
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">{formatRupiah(item.totalPaid)}</td>
                    <td className="whitespace-nowrap px-4 py-3 font-semibold tabular-nums">
                      {formatRupiah(item.totalOutstanding)}
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {formatDate(item.oldestOpenDate)}
                    </td>
                    <td className="px-4 py-2">
                      <div className="flex flex-wrap gap-1">
                        <Link
                          to={`/pembelian/utang/${item.supplierId}`}
                          className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-3 text-sm font-semibold text-on-surface hover:bg-surface-container-low"
                        >
                          <Eye aria-hidden="true" size={17} />
                          Detail
                        </Link>
                        {isAdmin && item.totalOutstanding !== "0" ? (
                          <Link
                            to={`/pembelian/utang/${item.supplierId}`}
                            className="inline-flex min-h-11 items-center gap-2 rounded-sm bg-primary px-3 text-sm font-semibold text-on-primary hover:bg-primary/90"
                          >
                            <Wallet aria-hidden="true" size={17} />
                            Bayar Utang
                          </Link>
                        ) : null}
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <div className="space-y-3 lg:hidden">
            {items.map((item) => (
              <PayableCard key={item.supplierId} item={item} isAdmin={isAdmin} />
            ))}
          </div>

          <div className="flex items-center justify-between gap-3">
            <p className="text-sm text-on-surface-variant">
              Menampilkan {total === 0 ? 0 : offset + 1}–{offset + items.length} dari {total} supplier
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
