import { useEffect, useState } from "react";
import { Link } from "react-router-dom";
import { ChevronLeft, ChevronRight, Eye } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { CashierNav } from "../components/CashierNav";
import { useCashierSessionGuard } from "../components/useCashierSessionGuard";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { DateField } from "../components/ui/DateField";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { SelectField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  listCustomers,
  type Customer,
} from "../services/customerService";
import {
  listCashierProfiles,
  type CashierProfileOption,
} from "../services/profileService";
import {
  saleList,
  SaleServiceError,
  type SaleListPage,
} from "../services/saleService";
import { formatDateTimeWIB, formatRupiah } from "../utils/formatters";

const CASHIER_PAGE_SIZE = 10;
const ADMIN_PAGE_SIZE = 20;

function errorMessage(error: unknown, fallback: string): string {
  if (error instanceof Error && error.message.trim() !== "") {
    return error.message;
  }
  return fallback;
}

function isPositiveMoney(value: string | null | undefined): boolean {
  return Boolean(value && /^\d+$/.test(value) && BigInt(value) > 0n);
}

/**
 * Riwayat penjualan: KASIR melihat "Transaksi Anda dalam 7 hari terakhir"
 * (daftar kartu + paginasi), OWNER/ADMIN melihat tabel dengan filter tanggal,
 * kasir, dan pelanggan. Data biaya/laba hanya ditampilkan untuk manajer dan
 * hanya tersedia bila server mengirimkannya.
 */
export function SalesHistoryPage() {
  const { user } = useAuth();
  const isCashier = user?.role === "CASHIER";
  return isCashier ? <CashierHistory /> : <AdminHistory />;
}

function CashierHistory() {
  const handleSessionError = useCashierSessionGuard();
  const [page, setPage] = useState<SaleListPage | null>(null);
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
    void saleList({ limit: CASHIER_PAGE_SIZE, offset })
      .then((result) => {
        if (active) setPage(result);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        if (handleSessionError(cause)) return;
        setPage(null);
        setError(errorMessage(cause, "Gagal memuat riwayat penjualan."));
        setErrorCode(cause instanceof SaleServiceError ? (cause.code ?? null) : null);
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [offset, reloadTick, handleSessionError]);

  const items = page?.items ?? [];
  const total = page?.total ?? 0;
  const hasPrev = offset > 0;
  const hasNext = page ? offset + CASHIER_PAGE_SIZE < page.total : false;

  return (
    <section
      className="mx-auto max-w-3xl space-y-5"
      aria-labelledby="cashier-history-title"
    >
      <CashierNav />
      <div>
        <h1
          id="cashier-history-title"
          className="text-2xl font-semibold text-on-surface"
        >
          Riwayat Penjualan
        </h1>
        <p className="mt-1 text-sm text-on-surface-variant">
          Transaksi Anda dalam 7 hari terakhir
        </p>
      </div>

      {loading ? (
        <div
          role="status"
          aria-label="Memuat riwayat penjualan"
          className="space-y-3"
        >
          <Skeleton className="h-28 w-full" />
          <Skeleton className="h-28 w-full" />
          <Skeleton className="h-28 w-full" />
        </div>
      ) : error ? (
        errorCode === "AUTH2" ? (
          <Card>
            <div role="alert" className="space-y-3 text-center">
              <p className="text-sm text-on-surface">{error}</p>
              <Link
                to="/kasir"
                className="inline-flex min-h-11 items-center justify-center rounded-sm bg-primary px-4 font-semibold text-on-primary"
              >
                Ke Halaman Kasir
              </Link>
            </div>
          </Card>
        ) : (
          <Card>
            <ErrorState
              description={error}
              onRetry={() => setReloadTick((value) => value + 1)}
            />
          </Card>
        )
      ) : items.length === 0 ? (
        <Card>
          <EmptyState
            title="Belum ada transaksi dalam 7 hari terakhir."
            description="Transaksi yang Anda simpan akan muncul di sini."
          />
        </Card>
      ) : (
        <>
          <ul role="list" className="space-y-3">
            {items.map((item) => (
              <li key={item.saleId}>
                <Card className="space-y-3 p-4">
                  <div className="flex flex-wrap items-start justify-between gap-2">
                    <div className="min-w-0">
                      <h2 className="font-mono text-sm font-semibold text-on-surface">
                        {item.saleNumber}
                      </h2>
                      <p className="mt-1 text-xs tabular-nums text-on-surface-variant">
                        {formatDateTimeWIB(item.soldAt)}
                        {item.customerName ? ` · ${item.customerName}` : ""}
                      </p>
                    </div>
                    <div className="flex flex-wrap gap-2">
                      {isPositiveMoney(item.creditAmount) ? (
                        <StatusBadge kind="warning">Kredit</StatusBadge>
                      ) : null}
                    </div>
                  </div>
                  <dl className="grid grid-cols-2 gap-3 border-t border-outline-variant pt-3 text-sm">
                    <div>
                      <dt className="text-xs text-on-surface-variant">Total</dt>
                      <dd className="mt-1 font-semibold tabular-nums text-on-surface">
                        {formatRupiah(item.totalFinal)}
                      </dd>
                    </div>
                    {isPositiveMoney(item.receivableRemaining) &&
                    item.receivableRemaining ? (
                      <div>
                        <dt className="text-xs text-on-surface-variant">
                          Piutang
                        </dt>
                        <dd className="mt-1 font-semibold tabular-nums text-warning">
                          {formatRupiah(item.receivableRemaining)}
                        </dd>
                      </div>
                    ) : null}
                  </dl>
                  <Link
                    to={`/penjualan/${item.saleId}`}
                    className="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
                  >
                    <Eye aria-hidden="true" size={17} />
                    Detail
                  </Link>
                </Card>
              </li>
            ))}
          </ul>

          <div className="flex flex-wrap items-center justify-between gap-3">
            <p className="text-sm text-on-surface-variant">
              Menampilkan {offset + 1}–{offset + items.length} dari {total}{" "}
              transaksi
            </p>
            <div className="flex gap-2">
              <Button
                variant="outlined"
                disabled={!hasPrev || loading}
                onClick={() =>
                  setOffset((current) =>
                    Math.max(0, current - CASHIER_PAGE_SIZE),
                  )
                }
              >
                <ChevronLeft aria-hidden="true" size={16} />
                Sebelumnya
              </Button>
              <Button
                variant="outlined"
                disabled={!hasNext || loading}
                onClick={() =>
                  setOffset((current) => current + CASHIER_PAGE_SIZE)
                }
              >
                Berikutnya
                <ChevronRight aria-hidden="true" size={16} />
              </Button>
            </div>
          </div>
        </>
      )}
    </section>
  );
}

function AdminHistory() {
  const [dateFrom, setDateFrom] = useState("");
  const [dateTo, setDateTo] = useState("");
  const [customerId, setCustomerId] = useState("");
  const [cashierUserId, setCashierUserId] = useState("");
  const [customers, setCustomers] = useState<Customer[]>([]);
  const [cashiers, setCashiers] = useState<CashierProfileOption[]>([]);
  const [optionsError, setOptionsError] = useState<string | null>(null);
  const [optionsReloadTick, setOptionsReloadTick] = useState(0);

  const [page, setPage] = useState<SaleListPage | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [offset, setOffset] = useState(0);
  const [reloadTick, setReloadTick] = useState(0);

  const rangeError =
    dateFrom !== "" && dateTo !== "" && dateFrom > dateTo
      ? "Tanggal awal tidak boleh setelah tanggal akhir."
      : null;

  useEffect(() => {
    let active = true;
    setOptionsError(null);
    void Promise.allSettled([
      listCustomers({
        search: "",
        category: null,
        status: "ACTIVE",
        limit: 100,
        offset: 0,
      }),
      listCashierProfiles(),
    ]).then(([customerResult, cashierResult]) => {
      if (!active) return;
      if (customerResult.status === "fulfilled") {
        setCustomers(customerResult.value.items);
      } else {
        setCustomers([]);
        setOptionsError(
          errorMessage(
            customerResult.reason,
            "Gagal memuat daftar pelanggan.",
          ),
        );
      }
      if (cashierResult.status === "fulfilled") {
        setCashiers(cashierResult.value);
      } else {
        setCashiers([]);
        setOptionsError((current) =>
          current ??
          errorMessage(cashierResult.reason, "Gagal memuat daftar kasir."),
        );
      }
    });
    return () => {
      active = false;
    };
  }, [optionsReloadTick]);

  useEffect(() => {
    if (rangeError) {
      setLoading(false);
      setPage(null);
      setError(null);
      return;
    }
    let active = true;
    setLoading(true);
    setError(null);
    void saleList({
      from: dateFrom || null,
      to: dateTo || null,
      customerId: customerId || null,
      cashierUserId: cashierUserId || null,
      limit: ADMIN_PAGE_SIZE,
      offset,
    })
      .then((result) => {
        if (active) setPage(result);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        setPage(null);
        setError(errorMessage(cause, "Gagal memuat daftar penjualan."));
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [dateFrom, dateTo, customerId, cashierUserId, offset, reloadTick, rangeError]);

  const items = page?.items ?? [];
  const total = page?.total ?? 0;
  const hasPrev = offset > 0;
  const hasNext = page ? offset + ADMIN_PAGE_SIZE < page.total : false;

  const resetFilters = () => {
    setDateFrom("");
    setDateTo("");
    setCustomerId("");
    setCashierUserId("");
    setOffset(0);
  };

  const hasActiveFilter =
    dateFrom !== "" ||
    dateTo !== "" ||
    customerId !== "" ||
    cashierUserId !== "";

  return (
    <section
      className="mx-auto max-w-6xl space-y-5"
      aria-labelledby="sales-history-title"
    >
      <div>
        <h1
          id="sales-history-title"
          className="text-2xl font-semibold text-on-surface"
        >
          Riwayat Penjualan
        </h1>
        <p className="mt-1 text-sm text-on-surface-variant">
          Semua transaksi penjualan toko.
        </p>
      </div>

      <Card className="space-y-4">
        <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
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
            onChange={(iso) => {
              setDateTo(iso);
              setOffset(0);
            }}
          />
          <SelectField
            label="Kasir"
            value={cashierUserId}
            onChange={(event) => {
              setCashierUserId(event.currentTarget.value);
              setOffset(0);
            }}
          >
            <option value="">Semua Kasir</option>
            {cashiers.map((cashier) => (
              <option key={cashier.userId} value={cashier.userId}>
                {cashier.fullName}
              </option>
            ))}
          </SelectField>
          <SelectField
            label="Pelanggan"
            value={customerId}
            onChange={(event) => {
              setCustomerId(event.currentTarget.value);
              setOffset(0);
            }}
          >
            <option value="">Semua Pelanggan</option>
            {customers.map((customer) => (
              <option key={customer.id} value={customer.id}>
                {customer.name}
              </option>
            ))}
          </SelectField>
        </div>
        {rangeError ? (
          <p
            role="alert"
            className="rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
          >
            {rangeError}
          </p>
        ) : null}
        {optionsError ? (
          <div
            role="alert"
            className="flex flex-wrap items-center justify-between gap-2 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
          >
            <span>{optionsError}</span>
            <Button
              variant="outlined"
              onClick={() => setOptionsReloadTick((value) => value + 1)}
            >
              Coba lagi
            </Button>
          </div>
        ) : null}
        <div className="flex flex-wrap items-center justify-between gap-2">
          <p className="text-sm text-on-surface-variant" role="status">
            Total transaksi:{" "}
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

      {loading ? (
        <Card>
          <div
            role="status"
            aria-label="Memuat daftar penjualan"
            className="space-y-4"
          >
            <Skeleton lines={2} />
            <Skeleton lines={2} />
            <Skeleton lines={2} />
          </div>
        </Card>
      ) : rangeError ? null : error ? (
        <Card>
          <ErrorState
            description={error}
            onRetry={() => setReloadTick((value) => value + 1)}
          />
        </Card>
      ) : items.length === 0 ? (
        <Card>
          <EmptyState
            title="Belum ada penjualan."
            description="Transaksi penjualan akan muncul di sini."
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
                    "Waktu",
                    "Kasir",
                    "Pelanggan",
                    "Total",
                    "Tunai",
                    "QRIS",
                    "Transfer",
                    "Kredit",
                    "Laba Kotor",
                    "Aksi",
                  ].map((heading) => (
                    <th
                      key={heading}
                      scope="col"
                      className="whitespace-nowrap px-3 py-3 font-medium"
                    >
                      {heading}
                    </th>
                  ))}
                </tr>
              </thead>
              <tbody className="divide-y divide-outline-variant">
                {items.map((item) => (
                  <tr
                    key={item.saleId}
                    className="hover:bg-surface-container-low"
                  >
                    <td className="whitespace-nowrap px-3 py-2">
                      <Link
                        to={`/penjualan/${item.saleId}`}
                        className="inline-flex min-h-11 items-center font-mono text-xs font-semibold text-primary underline-offset-2 hover:underline"
                      >
                        {item.saleNumber}
                      </Link>
                    </td>
                    <td className="whitespace-nowrap px-3 py-2 tabular-nums">
                      {formatDateTimeWIB(item.soldAt)}
                    </td>
                    <td className="px-3 py-2">{item.cashierUserName}</td>
                    <td className="px-3 py-2">
                      {item.customerName ?? "Umum"}
                    </td>
                    <td className="whitespace-nowrap px-3 py-2 font-semibold tabular-nums">
                      {formatRupiah(item.totalFinal)}
                    </td>
                    <td className="whitespace-nowrap px-3 py-2 tabular-nums">
                      {item.cashAmount !== null
                        ? formatRupiah(item.cashAmount)
                        : "—"}
                    </td>
                    <td className="whitespace-nowrap px-3 py-2 tabular-nums">
                      {item.qrisAmount !== null
                        ? formatRupiah(item.qrisAmount)
                        : "—"}
                    </td>
                    <td className="whitespace-nowrap px-3 py-2 tabular-nums">
                      {item.transferAmount !== null
                        ? formatRupiah(item.transferAmount)
                        : "—"}
                    </td>
                    <td className="whitespace-nowrap px-3 py-2 tabular-nums">
                      {formatRupiah(item.creditAmount)}
                    </td>
                    <td className="whitespace-nowrap px-3 py-2 tabular-nums">
                      {item.grossProfit !== null
                        ? formatRupiah(item.grossProfit)
                        : "—"}
                    </td>
                    <td className="px-3 py-2">
                      <Link
                        to={`/penjualan/${item.saleId}`}
                        className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-3 text-sm font-semibold text-on-surface hover:bg-surface-container-low"
                      >
                        <Eye aria-hidden="true" size={16} />
                        Detail
                      </Link>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <ul role="list" className="space-y-3 lg:hidden">
            {items.map((item) => (
              <li key={item.saleId}>
                <Card className="space-y-3 p-4">
                  <div className="flex flex-wrap items-start justify-between gap-2">
                    <div className="min-w-0">
                      <h2 className="font-mono text-sm font-semibold text-on-surface">
                        {item.saleNumber}
                      </h2>
                      <p className="mt-1 text-xs tabular-nums text-on-surface-variant">
                        {formatDateTimeWIB(item.soldAt)}
                      </p>
                      <p className="mt-1 text-sm text-on-surface-variant">
                        {item.cashierUserName} ·{" "}
                        {item.customerName ?? "Umum"}
                      </p>
                    </div>
                    <div className="flex flex-wrap gap-2">
                      {isPositiveMoney(item.creditAmount) ? (
                        <StatusBadge kind="warning">Kredit</StatusBadge>
                      ) : null}
                      {item.hasBelowCost ? (
                        <StatusBadge kind="warning">Di bawah modal</StatusBadge>
                      ) : null}
                    </div>
                  </div>
                  <dl className="grid grid-cols-2 gap-3 border-t border-outline-variant pt-3 text-sm">
                    <div>
                      <dt className="text-xs text-on-surface-variant">Total</dt>
                      <dd className="mt-1 font-semibold tabular-nums">
                        {formatRupiah(item.totalFinal)}
                      </dd>
                    </div>
                    <div>
                      <dt className="text-xs text-on-surface-variant">
                        Kredit
                      </dt>
                      <dd className="mt-1 tabular-nums">
                        {formatRupiah(item.creditAmount)}
                      </dd>
                    </div>
                    <div>
                      <dt className="text-xs text-on-surface-variant">
                        Laba Kotor
                      </dt>
                      <dd className="mt-1 tabular-nums">
                        {item.grossProfit !== null
                          ? formatRupiah(item.grossProfit)
                          : "—"}
                      </dd>
                    </div>
                  </dl>
                  <Link
                    to={`/penjualan/${item.saleId}`}
                    className="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
                  >
                    <Eye aria-hidden="true" size={17} />
                    Detail
                  </Link>
                </Card>
              </li>
            ))}
          </ul>

          <div className="flex flex-wrap items-center justify-between gap-3">
            <p className="text-sm text-on-surface-variant">
              Menampilkan {offset + 1}–{offset + items.length} dari {total}{" "}
              penjualan
            </p>
            <div className="flex gap-2">
              <Button
                variant="outlined"
                disabled={!hasPrev || loading}
                onClick={() =>
                  setOffset((current) => Math.max(0, current - ADMIN_PAGE_SIZE))
                }
              >
                <ChevronLeft aria-hidden="true" size={16} />
                Sebelumnya
              </Button>
              <Button
                variant="outlined"
                disabled={!hasNext || loading}
                onClick={() => setOffset((current) => current + ADMIN_PAGE_SIZE)}
              >
                Berikutnya
                <ChevronRight aria-hidden="true" size={16} />
              </Button>
            </div>
          </div>
        </>
      )}
    </section>
  );
}
