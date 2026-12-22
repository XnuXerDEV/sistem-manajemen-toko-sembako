import { useEffect, useState } from "react";
import { Link } from "react-router-dom";
import { ChevronLeft, ChevronRight } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { DateField } from "../components/ui/DateField";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  PurchaseReturnServiceError,
  purchaseReturnList,
  type PurchaseReturnListPage,
} from "../services/purchaseReturnService";
import { formatDateTimeWIB, formatRupiah } from "../utils/formatters";
import { CashierSessionRequired } from "./ReceivablesPage";

const PAGE_SIZE = 20;

export function PurchaseReturnListPage() {
  const { user } = useAuth();
  const isOwner = user?.role === "OWNER";
  const isAdmin = user?.role === "ADMIN";
  const canWrite = isOwner || isAdmin;

  if (!canWrite) {
    return <CashierSessionRequired />;
  }

  const [dateFrom, setDateFrom] = useState("");
  const [dateTo, setDateTo] = useState("");
  const [page, setPage] = useState<PurchaseReturnListPage | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [offset, setOffset] = useState(0);
  const [reloadTick, setReloadTick] = useState(0);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void purchaseReturnList({
      dateFrom: dateFrom || null,
      dateTo: dateTo || null,
      limit: PAGE_SIZE,
      offset,
    })
      .then((result) => {
        if (active) setPage(result);
      })
      .catch((err: unknown) => {
        if (active) {
          setError(
            err instanceof PurchaseReturnServiceError
              ? err.message
              : "Gagal memuat daftar retur supplier.",
          );
        }
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [dateFrom, dateTo, offset, reloadTick]);

  const items = page?.items ?? [];
  const total = page?.total ?? 0;
  const hasPrev = offset > 0;
  const hasNext = offset + items.length < total;

  const resetFilters = () => {
    setDateFrom("");
    setDateTo("");
    setOffset(0);
  };

  const hasActiveFilter = dateFrom !== "" || dateTo !== "";

  if (loading) {
    return (
      <section className="mx-auto max-w-6xl space-y-3" role="status" aria-label="Memuat daftar retur supplier">
        <Skeleton className="h-14 w-full" />
        <Skeleton className="h-20 w-full" />
        <Skeleton className="h-20 w-full" />
        <Skeleton className="h-20 w-full" />
      </section>
    );
  }

  if (error) {
    return (
      <section className="mx-auto max-w-6xl">
        <ErrorState description={error} onRetry={() => setReloadTick((c) => c + 1)} />
      </section>
    );
  }

  return (
    <section className="mx-auto max-w-6xl space-y-5" aria-labelledby="purchase-return-list-title">
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 id="purchase-return-list-title" className="text-2xl font-semibold text-on-surface">
            Retur ke Supplier
          </h1>
          <p className="mt-2 text-sm text-on-surface-variant">
            Daftar retur barang ke supplier.
          </p>
        </div>
      </div>

      <Card className="space-y-4 p-4 sm:p-5">
        <div className="grid gap-3 sm:grid-cols-3">
          <DateField
            label="Dari tanggal"
            value={dateFrom}
            onChange={(iso) => {
              setDateFrom(iso);
              setOffset(0);
            }}
          />
          <DateField
            label="Sampai tanggal"
            value={dateTo}
            error={
              dateFrom && dateTo && dateFrom > dateTo
                ? "Tanggal selesai tidak boleh sebelum tanggal mulai."
                : undefined
            }
            onChange={(iso) => {
              setDateTo(iso);
              setOffset(0);
            }}
          />
        </div>
        <div className="flex flex-wrap items-center justify-between gap-2">
          <p className="text-sm text-on-surface-variant" role="status">
            Total retur:{" "}
            <span className="font-semibold tabular-nums text-on-surface">
              {total}
            </span>
          </p>
          {hasActiveFilter ? (
            <Button variant="outlined" onClick={resetFilters}>
              Reset Filter
            </Button>
          ) : null}
        </div>
      </Card>

      {items.length === 0 ? (
        <Card>
          <EmptyState
            title={hasActiveFilter ? "Retur tidak ditemukan" : "Belum ada retur"}
            description={
              hasActiveFilter
                ? "Coba ubah kata pencarian atau filter."
                : "Belum ada retur ke supplier yang dicatat."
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
                    "Nomor",
                    "Pembelian",
                    "Waktu",
                    "Nilai",
                    "Utang berkurang",
                    "Uang kembali",
                    "Aksi",
                  ].map((heading) => (
                    <th key={heading} scope="col" className="px-4 py-3 font-medium">
                      {heading}
                    </th>
                  ))}
                </tr>
              </thead>
              <tbody className="divide-y divide-outline-variant">
                {items.map((item) => (
                  <tr key={item.returnId} className="hover:bg-surface-container-low">
                    <td className="whitespace-nowrap px-4 py-3 font-mono text-xs">
                      {item.returnNumber}
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 font-mono text-xs">
                      {item.docNumber}
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {formatDateTimeWIB(item.returnedAt)}
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 font-semibold tabular-nums">
                      {formatRupiah(item.totalValue)}
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {formatRupiah(item.payableReduction)}
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {formatRupiah(item.refundReceived)}
                    </td>
                    <td className="px-4 py-2">
                      <Link
                        to={`/pembelian/retur/${item.returnId}`}
                        className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-3 text-sm font-semibold text-on-surface hover:bg-surface-container-low"
                      >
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
              <Card key={item.returnId} className="space-y-2 p-4 text-sm">
                <div className="flex items-start justify-between gap-2">
                  <div className="min-w-0">
                    <h2 className="font-semibold text-on-surface">
                      {item.returnNumber}
                    </h2>
                    <p className="mt-1 text-xs tabular-nums text-on-surface-variant">
                      {formatDateTimeWIB(item.returnedAt)} · Pembelian{" "}
                      {item.docNumber}
                    </p>
                  </div>
                  <StatusBadge kind="neutral">Retur</StatusBadge>
                </div>
                <dl className="grid grid-cols-2 gap-3 border-t border-outline-variant pt-3 text-sm">
                  <div>
                    <dt className="text-xs text-on-surface-variant">Nilai retur</dt>
                    <dd className="mt-1 font-semibold tabular-nums text-on-surface">
                      {formatRupiah(item.totalValue)}
                    </dd>
                  </div>
                  <div>
                    <dt className="text-xs text-on-surface-variant">Utang berkurang</dt>
                    <dd className="mt-1 tabular-nums text-on-surface">
                      {formatRupiah(item.payableReduction)}
                    </dd>
                  </div>
                  <div>
                    <dt className="text-xs text-on-surface-variant">Uang kembali</dt>
                    <dd className="mt-1 tabular-nums text-on-surface">
                      {formatRupiah(item.refundReceived)}
                    </dd>
                  </div>
                </dl>
                <Link
                  to={`/pembelian/retur/${item.returnId}`}
                  className="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
                >
                  Lihat Detail
                </Link>
              </Card>
            ))}
          </div>

          <div className="flex items-center justify-between gap-3">
            <p className="text-sm text-on-surface-variant">
              Menampilkan {offset + 1}–{offset + items.length} dari {total} retur
            </p>
            <div className="flex gap-2">
              <Button
                variant="outlined"
                disabled={!hasPrev || loading}
                onClick={() => setOffset((current) => Math.max(0, current - PAGE_SIZE))}
              >
                <ChevronLeft aria-hidden="true" size={16} />
                Sebelumnya
              </Button>
              <Button
                variant="outlined"
                disabled={!hasNext || loading}
                onClick={() => setOffset((current) => current + PAGE_SIZE)}
              >
                Selanjutnya
                <ChevronRight aria-hidden="true" size={16} />
              </Button>
            </div>
          </div>
        </>
      )}
    </section>
  );
}
