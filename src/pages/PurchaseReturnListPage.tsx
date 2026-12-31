import { useEffect, useState } from "react";
import { Link, useNavigate } from "react-router-dom";
import { ChevronLeft, ChevronRight, Package } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { AccessDenied } from "../components/ui/AccessDenied";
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
  type PurchaseReturnListPage as PurchaseReturnListPageData,
} from "../services/purchaseReturnService";
import { formatDateTimeWIB, formatRupiah } from "../utils/formatters";
import { errorMessage } from "./saleReturnShared";

const PAGE_SIZE = 20;

/**
 * Daftar retur supplier dapat dibaca OWNER dan ADMIN. Kasir ditolak tanpa
 * memanggil layanan (server juga menolak AUTH2 lewat `purchase_return_list`).
 */
export function PurchaseReturnListPage() {
  const { user } = useAuth();
  const navigate = useNavigate();
  const canRead = user?.role === "OWNER" || user?.role === "ADMIN";

  if (!canRead) {
    return (
      <AccessDenied
        description="Hanya Owner atau Admin yang dapat melihat retur supplier."
        onBack={() => navigate("/")}
      />
    );
  }

  return <PurchaseReturnListContent />;
}

function PurchaseReturnListContent() {
  const navigate = useNavigate();
  const [dateFrom, setDateFrom] = useState("");
  const [dateTo, setDateTo] = useState("");
  const [page, setPage] = useState<PurchaseReturnListPageData | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [errorCode, setErrorCode] = useState<string | null>(null);
  const [offset, setOffset] = useState(0);
  const [reloadTick, setReloadTick] = useState(0);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    setErrorCode(null);
    void purchaseReturnList({
      dateFrom: dateFrom || null,
      dateTo: dateTo || null,
      limit: PAGE_SIZE,
      offset,
    })
      .then((result) => {
        if (active) setPage(result);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        setPage(null);
        setError(errorMessage(cause, "Gagal memuat daftar retur supplier."));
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
  const dateRangeError =
    dateFrom && dateTo && dateFrom > dateTo
      ? "Tanggal selesai tidak boleh sebelum tanggal mulai."
      : undefined;

  if (loading) {
    return (
      <section
        className="mx-auto max-w-6xl space-y-3"
        role="status"
        aria-label="Memuat daftar retur supplier"
      >
        <Skeleton className="h-14 w-full" />
        <Skeleton className="h-20 w-full" />
        <Skeleton className="h-20 w-full" />
        <Skeleton className="h-20 w-full" />
      </section>
    );
  }

  if (error) {
    if (errorCode === "AUTH2") {
      return (
        <AccessDenied
          description={error}
          onBack={() => navigate("/")}
        />
      );
    }
    return (
      <section className="mx-auto max-w-6xl">
        <ErrorState
          description={error}
          onRetry={() => setReloadTick((value) => value + 1)}
          retryLabel="Coba lagi"
        />
      </section>
    );
  }

  return (
    <section
      className="mx-auto max-w-6xl space-y-5"
      aria-labelledby="purchase-return-list-title"
    >
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div className="min-w-0">
          <div className="flex items-center gap-2">
            <Package aria-hidden="true" className="text-primary" size={22} />
            <h1
              id="purchase-return-list-title"
              className="text-2xl font-semibold text-on-surface"
            >
              Retur ke Supplier
            </h1>
          </div>
          <p className="mt-2 text-sm text-on-surface-variant">
            Daftar retur barang ke supplier.
          </p>
        </div>
      </div>

      <Card className="space-y-4">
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
            error={dateRangeError}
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
                ? "Tidak ada retur pada rentang tanggal tersebut."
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
                    <th
                      key={heading}
                      scope="col"
                      className="border-b border-r border-outline-variant px-4 py-3 font-medium last:border-r-0"
                    >
                      {heading}
                    </th>
                  ))}
                </tr>
              </thead>
              <tbody className="[&>tr:last-child>td]:border-b-0">
                {items.map((item) => (
                  <tr
                    key={item.returnId}
                    className="hover:bg-surface-container-low"
                  >
                    <td className="whitespace-nowrap border-b border-r border-outline-variant px-4 py-3 font-mono text-xs">
                      {item.returnNumber}
                    </td>
                    <td className="whitespace-nowrap border-b border-r border-outline-variant px-4 py-3 font-mono text-xs">
                      {item.docNumber}
                    </td>
                    <td className="whitespace-nowrap border-b border-r border-outline-variant px-4 py-3 tabular-nums">
                      {formatDateTimeWIB(item.returnedAt)}
                    </td>
                    <td className="whitespace-nowrap border-b border-r border-outline-variant px-4 py-3 font-semibold tabular-nums">
                      {formatRupiah(item.totalValue)}
                    </td>
                    <td className="whitespace-nowrap border-b border-r border-outline-variant px-4 py-3 tabular-nums">
                      {formatRupiah(item.payableReduction)}
                    </td>
                    <td className="whitespace-nowrap border-b border-r border-outline-variant px-4 py-3 tabular-nums">
                      {formatRupiah(item.refundReceived)}
                    </td>
                    <td className="border-b border-outline-variant px-4 py-2">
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
              <Card key={item.returnId} className="space-y-3 p-4 text-sm">
                <div className="flex items-start justify-between gap-2">
                  <div className="min-w-0">
                    <h2 className="break-words font-mono text-sm font-semibold text-on-surface">
                      {item.returnNumber}
                    </h2>
                    <p className="mt-1 break-words text-xs tabular-nums text-on-surface-variant">
                      {formatDateTimeWIB(item.returnedAt)} · Pembelian{" "}
                      <span className="font-mono">{item.docNumber}</span>
                    </p>
                  </div>
                  <StatusBadge kind="neutral">Retur</StatusBadge>
                </div>
                <dl className="grid grid-cols-2 gap-3 border-t border-outline-variant pt-3 text-sm">
                  <div className="min-w-0">
                    <dt className="text-xs text-on-surface-variant">
                      Nilai retur
                    </dt>
                    <dd className="mt-1 break-words font-semibold tabular-nums text-on-surface">
                      {formatRupiah(item.totalValue)}
                    </dd>
                  </div>
                  <div className="min-w-0">
                    <dt className="text-xs text-on-surface-variant">
                      Mengurangi utang
                    </dt>
                    <dd className="mt-1 break-words tabular-nums text-on-surface">
                      {formatRupiah(item.payableReduction)}
                    </dd>
                  </div>
                  <div className="min-w-0">
                    <dt className="text-xs text-on-surface-variant">
                      Uang kembali
                    </dt>
                    <dd className="mt-1 break-words tabular-nums text-on-surface">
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

          <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
            <p className="text-sm text-on-surface-variant">
              Menampilkan {offset + 1}–{offset + items.length} dari {total}{" "}
              retur
            </p>
            <div className="flex gap-2">
              <Button
                variant="outlined"
                disabled={!hasPrev || loading}
                onClick={() =>
                  setOffset((current) => Math.max(0, current - PAGE_SIZE))
                }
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
