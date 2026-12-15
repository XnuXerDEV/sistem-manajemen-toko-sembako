import { useEffect, useState } from "react";
import { Link } from "react-router-dom";
import { Eye, PackagePlus } from "lucide-react";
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
  listStockSummary,
  listStockTransferRequests,
  StockServiceError,
  type StockSummaryFilter,
  type StockSummaryItem,
} from "../services/stockService";
import { formatQuantity, formatRupiah } from "../utils/formatters";

const PAGE_SIZE = 50;

function message(error: unknown, fallback: string): string {
  return error instanceof StockServiceError ? error.message : fallback;
}

function StockStatusBadges({ item }: { item: StockSummaryItem }) {
  return (
    <div className="flex flex-wrap gap-1">
      {item.isOut ? <StatusBadge kind="error">Stok habis</StatusBadge> : null}
      {!item.isOut && item.isLow ? (
        <StatusBadge kind="warning">Stok menipis</StatusBadge>
      ) : null}
      {item.hasExpiring ? (
        <StatusBadge kind="warning">Segera kedaluwarsa</StatusBadge>
      ) : null}
      {!item.isOut && !item.isLow && !item.hasExpiring ? (
        <StatusBadge kind="success">Tersedia</StatusBadge>
      ) : null}
    </div>
  );
}

function StockCard({
  item,
  canSeeDetail,
  canSeeValue,
}: {
  item: StockSummaryItem;
  canSeeDetail: boolean;
  canSeeValue: boolean;
}) {
  return (
    <Card className="space-y-3 p-4">
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <h2 className="truncate font-semibold text-on-surface">{item.name}</h2>
          <p className="mt-1 font-mono text-xs text-on-surface-variant">{item.sku}</p>
        </div>
        <StockStatusBadges item={item} />
      </div>
      <dl className="grid grid-cols-3 gap-3 border-t border-outline-variant pt-3 text-sm">
        <div>
          <dt className="text-xs text-on-surface-variant">Gudang</dt>
          <dd className="mt-1 font-semibold tabular-nums">
            {formatQuantity(item.warehouseQty, item.baseUnitCode)}
          </dd>
        </div>
        <div>
          <dt className="text-xs text-on-surface-variant">Toko</dt>
          <dd className="mt-1 font-semibold tabular-nums">
            {formatQuantity(item.storeQty, item.baseUnitCode)}
          </dd>
        </div>
        <div>
          <dt className="text-xs text-on-surface-variant">Total</dt>
          <dd className="mt-1 font-semibold tabular-nums">
            {formatQuantity(item.totalQty, item.baseUnitCode)}
          </dd>
        </div>
      </dl>
      {canSeeValue ? (
        <p className="text-sm text-on-surface-variant">
          Nilai persediaan:{" "}
          <span className="font-semibold tabular-nums">
            {item.inventoryValue !== null ? formatRupiah(item.inventoryValue) : "—"}
          </span>
        </p>
      ) : null}
      {canSeeDetail ? (
        <div className="border-t border-outline-variant pt-2">
          <Link
            to={`/stok/${item.productId}`}
            className="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
          >
            <Eye aria-hidden="true" size={17} />
            Detail stok
          </Link>
        </div>
      ) : null}
    </Card>
  );
}

export function StockListPage() {
  const { user } = useAuth();
  const role = user?.role;
  const canSeeDetail = role === "OWNER" || role === "ADMIN";
  const canSeeValue = canSeeDetail;
  const isAdmin = role === "ADMIN";

  const [items, setItems] = useState<StockSummaryItem[]>([]);
  const [total, setTotal] = useState(0);
  const [loading, setLoading] = useState(true);
  const [listError, setListError] = useState<string | null>(null);
  const [search, setSearch] = useState("");
  const [debouncedSearch, setDebouncedSearch] = useState("");
  const [filter, setFilter] = useState<StockSummaryFilter>("ALL");
  const [page, setPage] = useState<{ key: string; offset: number }>({
    key: "",
    offset: 0,
  });
  const [reloadList, setReloadList] = useState(0);
  const [pendingCount, setPendingCount] = useState<number | null>(null);

  useEffect(() => {
    if (!isAdmin) return;
    let active = true;
    void listStockTransferRequests({ status: "PENDING", limit: 1, offset: 0 })
      .then((result) => {
        if (active) setPendingCount(result.counts.pending);
      })
      .catch(() => {
        if (active) setPendingCount(null);
      });
    return () => {
      active = false;
    };
  }, [isAdmin, reloadList]);

  const filterKey = JSON.stringify([debouncedSearch.trim(), filter]);
  const pageOffset = page.key === filterKey ? page.offset : 0;
  const hasPrevious = pageOffset > 0;
  const canGoNext = pageOffset + items.length < total;

  useEffect(() => {
    const timer = window.setTimeout(() => setDebouncedSearch(search.trim()), 300);
    return () => window.clearTimeout(timer);
  }, [search]);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setListError(null);
    void listStockSummary({
      search: debouncedSearch,
      filter,
      limit: PAGE_SIZE,
      offset: pageOffset,
    })
      .then((result) => {
        if (active) {
          setItems(result.items);
          setTotal(result.total);
        }
      })
      .catch((error: unknown) => {
        if (active) setListError(message(error, "Gagal memuat daftar stok."));
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [debouncedSearch, filter, filterKey, pageOffset, reloadList]);

  const reload = () => setReloadList((current) => current + 1);
  const nextPage = () => {
    if (pageOffset + items.length >= total) return;
    setPage({ key: filterKey, offset: pageOffset + PAGE_SIZE });
  };
  const previousPage = () =>
    setPage({ key: filterKey, offset: Math.max(0, pageOffset - PAGE_SIZE) });

  const hasFilter = debouncedSearch !== "" || filter !== "ALL";

  return (
    <section className="mx-auto max-w-6xl space-y-5" aria-labelledby="stock-title">
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 id="stock-title" className="text-2xl font-semibold text-on-surface">
            Stok
          </h1>
          <p className="mt-2 text-sm text-on-surface-variant">
            Saldo persediaan per produk di Gudang dan Toko.
          </p>
        </div>
        <div className="flex flex-wrap gap-2">
          {isAdmin ? (
            <>
              <Link
                to="/stok/awal"
                className="inline-flex min-h-11 items-center gap-2 rounded-sm bg-primary px-4 font-semibold text-on-primary hover:bg-primary/90"
              >
                <PackagePlus aria-hidden="true" size={18} />
                Catat Stok Awal
              </Link>
              <Link
                to="/stok/pindah"
                className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
              >
                Pindahkan Stok
              </Link>
              <Link
                to="/stok/permintaan"
                className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
              >
                {pendingCount !== null
                  ? `Permintaan Masuk (${pendingCount})`
                  : "Permintaan Masuk"}
              </Link>
              <Link
                to="/stok/opname"
                className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
              >
                Stok Opname
              </Link>
            </>
          ) : role === "OWNER" ? (
            <>
              <Link
                to="/stok/pindah/riwayat"
                className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
              >
                Riwayat
              </Link>
              <Link
                to="/stok/permintaan"
                className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
              >
                Permintaan
              </Link>
              <Link
                to="/stok/opname"
                className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
              >
                Stok Opname
              </Link>
            </>
          ) : role === "CASHIER" ? (
            <Link
              to="/stok/permintaan"
              className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
            >
              Ajukan Permintaan
            </Link>
          ) : null}
          {role === "OWNER" || role === "ADMIN" || role === "CASHIER" ? (
            <Link
              to="/stok/peringatan"
              className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
            >
              Peringatan
            </Link>
          ) : null}
        </div>
      </div>

      <Card className="space-y-4 p-4 sm:p-5">
        <div className="grid gap-3 sm:grid-cols-[minmax(16rem,1fr)_12rem]">
          <SearchBar
            value={search}
            onChange={(value) => {
              setSearch(value);
              setPage({ key: "", offset: 0 });
            }}
            label="Cari stok berdasarkan nama, alias, atau SKU"
            placeholder="Cari nama, alias, atau SKU"
          />
          <SelectField
            label="Filter stok"
            value={filter}
            onChange={(event) => {
              setFilter(event.target.value as StockSummaryFilter);
              setPage({ key: "", offset: 0 });
            }}
          >
            <option value="ALL">Semua stok</option>
            <option value="LOW">Stok menipis</option>
            <option value="EXPIRING">Segera kedaluwarsa</option>
            <option value="OUT">Stok habis</option>
          </SelectField>
        </div>
      </Card>

      {loading ? (
        <div className="space-y-3" role="status" aria-label="Memuat daftar stok">
          <Skeleton className="h-14 w-full" />
          <Skeleton className="h-20 w-full" />
          <Skeleton className="h-20 w-full" />
          <Skeleton className="h-20 w-full" />
        </div>
      ) : listError ? (
        <ErrorState description={listError} onRetry={reload} />
      ) : items.length === 0 ? (
        <Card>
          <EmptyState
            title={hasFilter ? "Stok tidak ditemukan" : "Belum ada stok"}
            description={
              hasFilter
                ? "Coba ubah kata pencarian atau filter."
                : "Stok akan muncul setelah stok awal dicatat."
            }
          />
        </Card>
      ) : (
        <>
          <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
            <table className="w-full border-collapse text-left text-sm">
              <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                <tr>
                  {[
                    "SKU",
                    "Nama",
                    "Gudang",
                    "Toko",
                    "Total",
                    ...(canSeeValue ? ["Nilai persediaan"] : []),
                    "Status",
                    ...(canSeeDetail ? ["Aksi"] : []),
                  ].map((heading) => (
                    <th key={heading} scope="col" className="px-4 py-3 font-medium">
                      {heading}
                    </th>
                  ))}
                </tr>
              </thead>
              <tbody className="divide-y divide-outline-variant">
                {items.map((item) => (
                  <tr key={item.productId} className="hover:bg-surface-container-low">
                    <td className="whitespace-nowrap px-4 py-3 font-mono text-xs">
                      {item.sku}
                    </td>
                    <td className="px-4 py-3 font-medium">{item.name}</td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {formatQuantity(item.warehouseQty, item.baseUnitCode)}
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {formatQuantity(item.storeQty, item.baseUnitCode)}
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 font-semibold tabular-nums">
                      {formatQuantity(item.totalQty, item.baseUnitCode)}
                    </td>
                    {canSeeValue ? (
                      <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                        {item.inventoryValue !== null
                          ? formatRupiah(item.inventoryValue)
                          : "—"}
                      </td>
                    ) : null}
                    <td className="px-4 py-3">
                      <StockStatusBadges item={item} />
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
              <StockCard
                key={item.productId}
                item={item}
                canSeeDetail={canSeeDetail}
                canSeeValue={canSeeValue}
              />
            ))}
          </div>

          <div className="flex items-center justify-between gap-3">
            <p className="text-sm text-on-surface-variant">
              Menampilkan {total === 0 ? 0 : pageOffset + 1}–
              {pageOffset + items.length} dari {total} stok
            </p>
            <div className="flex gap-2">
              <Button
                variant="outlined"
                disabled={!hasPrevious || loading}
                onClick={previousPage}
              >
                Sebelumnya
              </Button>
              <Button
                variant="outlined"
                disabled={!canGoNext || !items.length || loading}
                onClick={nextPage}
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
