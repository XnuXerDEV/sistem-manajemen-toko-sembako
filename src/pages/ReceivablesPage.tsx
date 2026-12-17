import { useEffect, useState, type ReactNode } from "react";
import { Link } from "react-router-dom";
import { useAuth } from "../auth/useAuth";
import { useCashierSession } from "../components/CashierSessionContext";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { SearchBar } from "../components/ui/SearchBar";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  ReceivableServiceError,
  receivableSummaryList,
  type ReceivableSummaryPage,
} from "../services/receivableService";
import { formatRupiah } from "../utils/formatters";
import { isoToDisplayDate } from "../utils/dates";

const PAGE_SIZE = 20;
const SEARCH_DEBOUNCE_MS = 300;

export function ReceivablesPage() {
  const { user } = useAuth();
  const isCashier = user?.role === "CASHIER";
  const { active } = useCashierSession();

  if (isCashier && !active) {
    return <CashierSessionRequired />;
  }
  return <ReceivablesContent />;
}

export function CashierSessionRequired() {
  return (
    <div className="mx-auto max-w-xl">
      <Card>
        <div className="flex flex-col items-center gap-3 py-6 text-center">
          <StatusBadge kind="warning">Sesi kasir belum aktif</StatusBadge>
          <p className="max-w-md text-sm leading-6 text-on-surface">
            Mulai sesi kasir di halaman Kasir terlebih dahulu.
          </p>
          <Link
            to="/kasir"
            className="inline-flex min-h-11 items-center rounded-sm bg-primary px-4 font-semibold text-on-primary"
          >
            Ke Halaman Kasir
          </Link>
        </div>
      </Card>
    </div>
  );
}

function ReceivablesContent() {
  const [searchInput, setSearchInput] = useState("");
  const [search, setSearch] = useState("");
  const [onlyOutstanding, setOnlyOutstanding] = useState(true);
  const [offset, setOffset] = useState(0);
  const [page, setPage] = useState<ReceivableSummaryPage | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

  useEffect(() => {
    const timer = window.setTimeout(() => {
      setSearch(searchInput.trim());
      setOffset(0);
    }, SEARCH_DEBOUNCE_MS);
    return () => window.clearTimeout(timer);
  }, [searchInput]);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void receivableSummaryList({
      search: search || null,
      onlyOutstanding,
      limit: PAGE_SIZE,
      offset,
    })
      .then((result) => {
        if (active) setPage(result);
      })
      .catch((cause: unknown) => {
        if (active) {
          setError(
            cause instanceof ReceivableServiceError
              ? cause.message
              : "Gagal memuat daftar piutang.",
          );
        }
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [search, onlyOutstanding, offset, reloadTick]);

  const hasPrev = offset > 0;
  const hasNext = page ? offset + PAGE_SIZE < page.total : false;

  return (
    <div className="mx-auto max-w-5xl space-y-5">
      <div>
        <h1 className="text-2xl font-semibold text-on-surface">Piutang Pelanggan</h1>
        <p className="mt-1 text-sm text-on-surface-variant">
          Daftar pelanggan dengan sisa piutang dan riwayat pembayarannya.
        </p>
      </div>

      <Card className="bg-primary text-on-primary">
        <p className="text-sm opacity-90">Total piutang</p>
        <p className="mt-1 text-2xl font-semibold tabular-nums">
          {formatRupiah(page?.totalOutstanding ?? "0")}
        </p>
        <p className="mt-1 text-sm opacity-90">
          {page?.totalOpenReceivableCount ?? 0} piutang terbuka
        </p>
      </Card>

      <div className="flex flex-col gap-3 sm:flex-row sm:items-end sm:justify-between">
        <SearchBar
          value={searchInput}
          onChange={setSearchInput}
          label="Cari pelanggan"
          placeholder="Cari nama atau nomor telepon..."
          className="w-full sm:max-w-sm"
        />
        <div
          role="group"
          aria-label="Filter piutang"
          className="flex gap-2"
        >
          <Button
            variant={onlyOutstanding ? "primary" : "outlined"}
            aria-pressed={onlyOutstanding}
            onClick={() => {
              setOnlyOutstanding(true);
              setOffset(0);
            }}
          >
            Berpiutang
          </Button>
          <Button
            variant={!onlyOutstanding ? "primary" : "outlined"}
            aria-pressed={!onlyOutstanding}
            onClick={() => {
              setOnlyOutstanding(false);
              setOffset(0);
            }}
          >
            Semua
          </Button>
        </div>
      </div>

      {loading ? (
        <Card>
          <div role="status" aria-label="Memuat daftar piutang" className="space-y-4">
            <Skeleton lines={2} />
            <Skeleton lines={2} />
            <Skeleton lines={2} />
          </div>
        </Card>
      ) : error ? (
        <Card>
          <ErrorState
            description={error}
            onRetry={() => setReloadTick((value) => value + 1)}
          />
        </Card>
      ) : page && page.items.length === 0 ? (
        <Card>
          <EmptyState
            title="Belum ada piutang"
            description="Belum ada piutang. Semua pelanggan sudah lunas."
          />
        </Card>
      ) : page ? (
        <Card>
          <ul className="divide-y divide-outline-variant">
            {page.items.map((item) => (
              <li
                key={item.customerId}
                className="flex flex-col gap-3 py-4 first:pt-0 last:pb-0 sm:flex-row sm:items-center sm:justify-between"
              >
                <div className="min-w-0">
                  <Link
                    to={`/piutang/${item.customerId}`}
                    className="inline-flex min-h-11 items-center text-base font-semibold text-on-surface underline-offset-2 hover:underline"
                  >
                    {item.customerName}
                  </Link>
                  <p className="text-sm text-on-surface-variant">
                    {item.customerPhone || "Tanpa nomor telepon"}
                  </p>
                  <p className="mt-1 text-sm text-on-surface-variant">
                    {item.openReceivableCount} piutang terbuka · Tertua sejak{" "}
                    {item.oldestOpenDate
                      ? isoToDisplayDate(item.oldestOpenDate)
                      : "—"}
                  </p>
                </div>
                <div className="flex flex-wrap items-center justify-between gap-3 sm:justify-end">
                  <p className="text-lg font-semibold tabular-nums text-on-surface">
                    {formatRupiah(item.outstanding)}
                  </p>
                  <Link
                    to={`/piutang/${item.customerId}`}
                    className="inline-flex min-h-11 items-center justify-center rounded-sm bg-primary px-4 text-sm font-semibold text-on-primary hover:bg-primary-container"
                  >
                    Terima Pembayaran
                  </Link>
                </div>
              </li>
            ))}
          </ul>

          <div className="mt-4 flex flex-wrap items-center justify-between gap-2 border-t border-outline-variant pt-3 text-sm text-on-surface-variant">
            <span>
              Menampilkan {offset + 1}–{offset + page.items.length} dari{" "}
              {page.total} pelanggan
            </span>
            <div className="flex gap-2">
              <Button
                variant="outlined"
                disabled={!hasPrev}
                onClick={() => setOffset(Math.max(0, offset - PAGE_SIZE))}
              >
                Sebelumnya
              </Button>
              <Button
                variant="outlined"
                disabled={!hasNext}
                onClick={() => setOffset(offset + PAGE_SIZE)}
              >
                Berikutnya
              </Button>
            </div>
          </div>
        </Card>
      ) : null}
    </div>
  );
}

export function ReceivableDetailShell({
  isCashier,
  active,
  children,
}: {
  isCashier: boolean;
  active: boolean;
  children: ReactNode;
}) {
  if (isCashier && !active) return <CashierSessionRequired />;
  return <>{children}</>;
}
