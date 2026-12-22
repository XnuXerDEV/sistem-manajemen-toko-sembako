import { useEffect, useState } from "react";
import { Link, useSearchParams } from "react-router-dom";
import { ChevronLeft, ChevronRight, Eye } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { CashierNav } from "../components/CashierNav";
import { useCashierSession } from "../components/CashierSessionContext";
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
  type SaleListItem,
  type SaleListPage,
} from "../services/saleService";
import {
  SaleReturnServiceError,
  saleReturnList,
  saleVoidList,
  type SaleReturnListPage,
  type SaleVoidListPage,
} from "../services/saleReturnService";
import { shiftIsoDate, todayWibIso } from "../utils/dates";
import { formatDateTimeWIB, formatRupiah } from "../utils/formatters";
import { errorMessage, isPositiveMoney, methodLabel } from "./saleReturnShared";
import { CashierSessionRequired } from "./ReceivablesPage";

const PAGE_SIZE = 20;

type HistoryTab = "penjualan" | "retur" | "dibatalkan";

const TABS: Array<{ key: HistoryTab; label: string; to: string }> = [
  { key: "penjualan", label: "Penjualan", to: "/penjualan" },
  { key: "retur", label: "Retur", to: "/penjualan?tab=retur" },
  { key: "dibatalkan", label: "Dibatalkan", to: "/penjualan?tab=dibatalkan" },
];

function returnStatusBadge(
  returnStatus: string | null | undefined,
): React.ReactElement | null {
  if (!returnStatus || returnStatus === "NONE") return null;
  if (returnStatus === "PARTIAL") {
    return <StatusBadge kind="warning">Retur sebagian</StatusBadge>;
  }
  if (returnStatus === "FULL") {
    return <StatusBadge kind="neutral">Retur penuh</StatusBadge>;
  }
  return null;
}

function HistoryTabs({ active }: { active: HistoryTab }) {
  const base =
    "inline-flex min-h-11 items-center rounded-sm px-4 font-semibold";
  const activeClass = "bg-primary text-on-primary";
  const inactiveClass =
    "border border-outline-variant bg-surface-container-lowest text-on-surface hover:bg-surface-container-low";
  return (
    <nav aria-label="Bagian riwayat penjualan" className="flex flex-wrap gap-2">
      {TABS.map((tab) => (
        <Link
          key={tab.key}
          to={tab.to}
          aria-current={active === tab.key ? "page" : undefined}
          className={`${base} ${active === tab.key ? activeClass : inactiveClass}`}
        >
          {tab.label}
        </Link>
      ))}
    </nav>
  );
}

function canActOnSale(
  item: SaleListItem,
  isCashier: boolean,
  userId: string | null,
): boolean {
  if (item.status !== "POSTED") return false;
  if (!isCashier) return true;
  return item.cashierUserId === userId;
}

function SaleActionLinks({
  item,
  isCashier,
  userId,
  fullWidth = false,
}: {
  item: SaleListItem;
  isCashier: boolean;
  userId: string | null;
  fullWidth?: boolean;
}) {
  if (!canActOnSale(item, isCashier, userId)) return null;
  const base = fullWidth
    ? "inline-flex min-h-11 w-full items-center justify-center rounded-sm border border-outline-variant bg-surface-container-lowest px-3 text-sm font-semibold text-on-surface hover:bg-surface-container-low"
    : "inline-flex min-h-11 items-center justify-center rounded-sm border border-outline-variant bg-surface-container-lowest px-3 text-sm font-semibold text-on-surface hover:bg-surface-container-low";
  if (fullWidth) {
    return (
      <div className="grid grid-cols-1 gap-2 sm:grid-cols-2">
        <Link to={`/penjualan/${item.saleId}/retur`} className={base}>
          Retur Barang
        </Link>
        <Link to={`/penjualan/${item.saleId}/batal`} className={base}>
          Batalkan Transaksi
        </Link>
      </div>
    );
  }
  return (
    <>
      <Link to={`/penjualan/${item.saleId}/retur`} className={base}>
        Retur Barang
      </Link>
      <Link to={`/penjualan/${item.saleId}/batal`} className={base}>
        Batalkan Transaksi
      </Link>
    </>
  );
}

/**
 * Riwayat penjualan satu tampilan untuk semua peran:
 * - OWNER/ADMIN melihat semua transaksi toko, termasuk HPP/laba/kerugian.
 * - KASIR melihat semua penjual dalam 7 hari terakhir (tanggal WIB), tanpa
 *   data biaya/HPP/laba/kerugian; tombol Retur/Batalkan hanya untuk penjualan
 *   miliknya sendiri. Server tetap pemutus akhir.
 */
export function SalesHistoryPage() {
  const { user } = useAuth();
  const isCashier = user?.role === "CASHIER";
  const userId = user?.id ?? null;
  const [searchParams] = useSearchParams();
  const rawTab = searchParams.get("tab");
  const activeTab: HistoryTab =
    rawTab === "retur" || rawTab === "dibatalkan" ? rawTab : "penjualan";

  return (
    <SalesHistoryView
      key={activeTab}
      activeTab={activeTab}
      isCashier={isCashier}
      userId={userId}
    />
  );
}

function SalesHistoryView({
  activeTab,
  isCashier,
  userId,
}: {
  activeTab: HistoryTab;
  isCashier: boolean;
  userId: string | null;
}) {
  const handleSessionError = useCashierSessionGuard();
  const { active: activeSession } = useCashierSession();
  const sessionId = activeSession?.sessionId ?? null;
  const sessionEpoch =
    activeSession == null ? null : String(activeSession.epoch);

  const todayIso = todayWibIso();
  const minDateIso = shiftIsoDate(todayIso, -6);

  const [dateFrom, setDateFrom] = useState("");
  const [dateTo, setDateTo] = useState("");
  const [customerId, setCustomerId] = useState("");
  const [cashierUserId, setCashierUserId] = useState("");
  const [customers, setCustomers] = useState<Customer[]>([]);
  const [cashiers, setCashiers] = useState<CashierProfileOption[]>([]);
  const [optionsError, setOptionsError] = useState<string | null>(null);
  const [optionsReloadTick, setOptionsReloadTick] = useState(0);

  const [salesPage, setSalesPage] = useState<SaleListPage | null>(null);
  const [returnsPage, setReturnsPage] = useState<SaleReturnListPage | null>(
    null,
  );
  const [voidsPage, setVoidsPage] = useState<SaleVoidListPage | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [errorCode, setErrorCode] = useState<string | null>(null);
  const [offset, setOffset] = useState(0);
  const [reloadTick, setReloadTick] = useState(0);

  const dateFromError =
    isCashier &&
    dateFrom !== "" &&
    (dateFrom < minDateIso || dateFrom > todayIso)
      ? "Tanggal awal harus berada dalam 7 hari terakhir."
      : undefined;
  const dateToError =
    isCashier &&
    dateTo !== "" &&
    (dateTo < minDateIso || dateTo > todayIso)
      ? "Tanggal akhir harus berada dalam 7 hari terakhir."
      : undefined;
  const reversedRange =
    dateFrom !== "" && dateTo !== "" && dateFrom > dateTo;
  const rangeError = reversedRange
    ? "Tanggal awal tidak boleh setelah tanggal akhir."
    : dateFromError || dateToError
      ? "Filter tanggal kasir dibatasi 7 hari terakhir."
      : null;

  const cashierTabNeedsSession =
    isCashier && activeTab !== "penjualan" && !activeSession;

  useEffect(() => {
    if (activeTab !== "penjualan") return;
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
      isCashier
        ? Promise.resolve<CashierProfileOption[]>([])
        : listCashierProfiles(),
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
  }, [optionsReloadTick, activeTab, isCashier]);

  useEffect(() => {
    if (rangeError || cashierTabNeedsSession) {
      setLoading(false);
      setSalesPage(null);
      setReturnsPage(null);
      setVoidsPage(null);
      setError(null);
      setErrorCode(null);
      return;
    }
    let active = true;
    setLoading(true);
    setError(null);
    setErrorCode(null);
    const request: Promise<unknown> =
      activeTab === "penjualan"
        ? saleList({
            from: dateFrom || null,
            to: dateTo || null,
            customerId: customerId || null,
            cashierUserId: isCashier ? null : cashierUserId || null,
            limit: PAGE_SIZE,
            offset,
          }).then((result) => {
            if (active) setSalesPage(result);
          })
        : activeTab === "retur"
          ? saleReturnList({
              from: dateFrom || null,
              to: dateTo || null,
              limit: PAGE_SIZE,
              offset,
              ...(isCashier
                ? {
                    cashierSession: activeSession
                      ? {
                          cashierSessionId: activeSession.sessionId,
                          epoch: activeSession.epoch,
                        }
                      : null,
                  }
                : {}),
            }).then((result) => {
              if (active) setReturnsPage(result);
            })
          : saleVoidList({
              from: dateFrom || null,
              to: dateTo || null,
              limit: PAGE_SIZE,
              offset,
              ...(isCashier
                ? {
                    cashierSession: activeSession
                      ? {
                          cashierSessionId: activeSession.sessionId,
                          epoch: activeSession.epoch,
                        }
                      : null,
                  }
                : {}),
            }).then((result) => {
              if (active) setVoidsPage(result);
            });
    void request
      .catch((cause: unknown) => {
        if (!active) return;
        if (handleSessionError(cause)) return;
        setSalesPage(null);
        setReturnsPage(null);
        setVoidsPage(null);
        const fallback =
          activeTab === "penjualan"
            ? "Gagal memuat daftar penjualan."
            : activeTab === "retur"
              ? "Gagal memuat daftar retur."
              : "Gagal memuat daftar pembatalan.";
        setError(errorMessage(cause, fallback));
        setErrorCode(
          cause instanceof SaleServiceError ||
            cause instanceof SaleReturnServiceError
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
    // activeSession dibandingkan lewat nilai primitifnya.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [
    activeTab,
    dateFrom,
    dateTo,
    customerId,
    cashierUserId,
    isCashier,
    offset,
    reloadTick,
    rangeError,
    cashierTabNeedsSession,
    sessionId,
    sessionEpoch,
    handleSessionError,
  ]);

  const salesItems = salesPage?.items ?? [];
  const returnItems = returnsPage?.items ?? [];
  const voidItems = voidsPage?.items ?? [];

  const total =
    activeTab === "penjualan"
      ? (salesPage?.total ?? 0)
      : activeTab === "retur"
        ? (returnsPage?.total ?? 0)
        : (voidsPage?.total ?? 0);

  const itemCount =
    activeTab === "penjualan"
      ? salesItems.length
      : activeTab === "retur"
        ? returnItems.length
        : voidItems.length;

  const hasPrev = offset > 0;
  const hasNext = offset + PAGE_SIZE < total;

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
    (activeTab === "penjualan" &&
      (customerId !== "" || (!isCashier && cashierUserId !== "")));

  const totalLabel =
    activeTab === "penjualan"
      ? "Total transaksi:"
      : activeTab === "retur"
        ? "Total retur:"
        : "Total pembatalan:";
  const itemNoun =
    activeTab === "penjualan"
      ? "penjualan"
      : activeTab === "retur"
        ? "retur"
        : "pembatalan";

  return (
    <section
      className="mx-auto max-w-6xl space-y-5"
      aria-labelledby="sales-history-title"
    >
      <CashierNav />
      <div>
        <h1
          id="sales-history-title"
          className="text-2xl font-semibold text-on-surface"
        >
          Riwayat Penjualan
        </h1>
        <p className="mt-1 text-sm text-on-surface-variant">
          {isCashier
            ? "Menampilkan penjualan 7 hari terakhir"
            : "Semua transaksi penjualan toko."}
        </p>
      </div>

      <HistoryTabs active={activeTab} />

      {cashierTabNeedsSession ? (
        <CashierSessionRequired />
      ) : (
        <>
          <Card className="space-y-4">
            <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
              <DateField
                label="Dari tanggal"
                value={dateFrom}
                min={isCashier ? minDateIso : undefined}
                max={isCashier ? todayIso : undefined}
                error={dateFromError}
                onChange={(iso) => {
                  setDateFrom(iso);
                  setOffset(0);
                }}
              />
              <DateField
                label="Sampai tanggal"
                value={dateTo}
                min={isCashier ? minDateIso : undefined}
                max={isCashier ? todayIso : undefined}
                error={dateToError}
                onChange={(iso) => {
                  setDateTo(iso);
                  setOffset(0);
                }}
              />
              {activeTab === "penjualan" ? (
                <>
                  {!isCashier ? (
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
                  ) : null}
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
                </>
              ) : null}
            </div>
            {rangeError ? (
              <p
                role="alert"
                className="rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
              >
                {rangeError}
              </p>
            ) : null}
            {activeTab === "penjualan" && optionsError ? (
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
                {totalLabel}{" "}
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
                aria-label={`Memuat daftar ${itemNoun}`}
                className="space-y-4"
              >
                <Skeleton lines={2} />
                <Skeleton lines={2} />
                <Skeleton lines={2} />
              </div>
            </Card>
          ) : rangeError ? null : error ? (
            errorCode === "AUTH2" && isCashier ? (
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
                  retryLabel="Coba lagi"
                />
              </Card>
            )
          ) : itemCount === 0 ? (
            <Card>
              {activeTab === "penjualan" ? (
                isCashier ? (
                  <EmptyState
                    title="Belum ada penjualan dalam 7 hari terakhir."
                    description="Penjualan dalam 7 hari terakhir akan muncul di sini."
                  />
                ) : (
                  <EmptyState
                    title="Belum ada penjualan."
                    description="Transaksi penjualan akan muncul di sini."
                  />
                )
              ) : activeTab === "retur" ? (
                isCashier ? (
                  <EmptyState
                    title="Belum ada retur."
                    description="Retur penjualan dalam 7 hari terakhir akan muncul di sini."
                  />
                ) : (
                  <EmptyState
                    title="Belum ada retur."
                    description="Retur penjualan akan muncul di sini."
                  />
                )
              ) : isCashier ? (
                <EmptyState
                  title="Belum ada transaksi dibatalkan."
                  description="Pembatalan dalam 7 hari terakhir akan muncul di sini."
                />
              ) : (
                <EmptyState
                  title="Belum ada transaksi dibatalkan."
                  description="Transaksi yang dibatalkan akan muncul di sini."
                />
              )}
            </Card>
          ) : (
            <>
              {activeTab === "penjualan" ? (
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
                            ...(isCashier ? [] : ["Laba Kotor"]),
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
                        {salesItems.map((item) => (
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
                              {item.status === "VOIDED" ? (
                                <div className="mt-1">
                                  <StatusBadge kind="error">
                                    Dibatalkan
                                  </StatusBadge>
                                </div>
                              ) : null}
                              {returnStatusBadge(item.returnStatus) && (
                                <div className="mt-1">
                                  {returnStatusBadge(item.returnStatus)}
                                </div>
                              )}
                            </td>
                            <td className="whitespace-nowrap px-3 py-2 tabular-nums">
                              {formatDateTimeWIB(item.soldAt)}
                            </td>
                            <td className="px-3 py-2">
                              <span className="sr-only">Kasir: </span>
                              {item.cashierUserName}
                            </td>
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
                            {!isCashier ? (
                              <td className="whitespace-nowrap px-3 py-2 tabular-nums">
                                {item.grossProfit !== null
                                  ? formatRupiah(item.grossProfit)
                                  : "—"}
                              </td>
                            ) : null}
                            <td className="px-3 py-2">
                              <div className="flex flex-wrap items-center gap-2">
                                <Link
                                  to={`/penjualan/${item.saleId}`}
                                  className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-3 text-sm font-semibold text-on-surface hover:bg-surface-container-low"
                                >
                                  <Eye aria-hidden="true" size={16} />
                                  Detail
                                </Link>
                                <SaleActionLinks
                                  item={item}
                                  isCashier={isCashier}
                                  userId={userId}
                                />
                              </div>
                            </td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>

                  <ul role="list" className="space-y-3 lg:hidden">
                    {salesItems.map((item) => (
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
                                Kasir: {item.cashierUserName}
                              </p>
                              <p className="mt-1 text-sm text-on-surface-variant">
                                Pelanggan: {item.customerName ?? "Umum"}
                              </p>
                            </div>
                            <div className="flex flex-wrap gap-2">
                              {item.status === "VOIDED" ? (
                                <StatusBadge kind="error">
                                  Dibatalkan
                                </StatusBadge>
                              ) : null}
                              {returnStatusBadge(item.returnStatus)}
                              {isPositiveMoney(item.creditAmount) ? (
                                <StatusBadge kind="warning">Kredit</StatusBadge>
                              ) : null}
                              {!isCashier && item.hasBelowCost ? (
                                <StatusBadge kind="warning">
                                  Di bawah modal
                                </StatusBadge>
                              ) : null}
                            </div>
                          </div>
                          <dl className="grid grid-cols-2 gap-3 border-t border-outline-variant pt-3 text-sm">
                            <div>
                              <dt className="text-xs text-on-surface-variant">
                                Total
                              </dt>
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
                            {isPositiveMoney(item.receivableRemaining) ? (
                              <div>
                                <dt className="text-xs text-on-surface-variant">
                                  Piutang
                                </dt>
                                <dd className="mt-1 font-semibold tabular-nums text-warning">
                                  {formatRupiah(
                                    item.receivableRemaining ?? "0",
                                  )}
                                </dd>
                              </div>
                            ) : null}
                            {!isCashier ? (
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
                            ) : null}
                          </dl>
                          <Link
                            to={`/penjualan/${item.saleId}`}
                            className="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
                          >
                            <Eye aria-hidden="true" size={17} />
                            Detail
                          </Link>
                          <SaleActionLinks
                            item={item}
                            isCashier={isCashier}
                            userId={userId}
                            fullWidth
                          />
                        </Card>
                      </li>
                    ))}
                  </ul>
                </>
              ) : activeTab === "retur" ? (
                <>
                  <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
                    <table className="w-full border-collapse text-left text-sm">
                      <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                        <tr>
                          {[
                            "Nomor",
                            "Penjualan",
                            "Waktu",
                            "Oleh",
                            "Nilai",
                            "Metode",
                            "Piutang dikurangi",
                            "Dibayar keluar",
                            ...(isCashier ? [] : ["Kerugian"]),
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
                        {returnItems.map((item) => (
                          <tr
                            key={item.returnId}
                            className="hover:bg-surface-container-low"
                          >
                            <td className="whitespace-nowrap px-3 py-2">
                              <Link
                                to={`/penjualan/retur/${item.returnId}`}
                                className="inline-flex min-h-11 items-center font-mono text-xs font-semibold text-primary underline-offset-2 hover:underline"
                              >
                                {item.returnNumber}
                              </Link>
                            </td>
                            <td className="whitespace-nowrap px-3 py-2">
                              <Link
                                to={`/penjualan/${item.saleId}`}
                                className="inline-flex min-h-11 items-center font-mono text-xs font-semibold text-primary underline-offset-2 hover:underline"
                              >
                                {item.saleNumber}
                              </Link>
                            </td>
                            <td className="whitespace-nowrap px-3 py-2 tabular-nums">
                              {formatDateTimeWIB(item.returnedAt)}
                            </td>
                            <td className="px-3 py-2">
                              {item.returnedByName}
                            </td>
                            <td className="whitespace-nowrap px-3 py-2 font-semibold tabular-nums">
                              {formatRupiah(item.refundTotal)}
                            </td>
                            <td className="px-3 py-2">
                              {methodLabel(item.refundMethod)}
                            </td>
                            <td className="whitespace-nowrap px-3 py-2 tabular-nums">
                              {formatRupiah(item.creditReduction)}
                            </td>
                            <td className="whitespace-nowrap px-3 py-2 tabular-nums">
                              {formatRupiah(item.payoutAmount)}
                            </td>
                            {!isCashier ? (
                              <td className="whitespace-nowrap px-3 py-2 font-semibold tabular-nums text-error">
                                {item.lossAmount !== null
                                  ? formatRupiah(item.lossAmount)
                                  : "—"}
                              </td>
                            ) : null}
                            <td className="px-3 py-2">
                              <Link
                                to={`/penjualan/retur/${item.returnId}`}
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
                    {returnItems.map((item) => (
                      <li key={item.returnId}>
                        <Card className="space-y-3 p-4">
                          <div className="flex flex-wrap items-start justify-between gap-2">
                            <div className="min-w-0">
                              <h2 className="font-mono text-sm font-semibold text-on-surface">
                                {item.returnNumber}
                              </h2>
                              <p className="mt-1 text-xs tabular-nums text-on-surface-variant">
                                {formatDateTimeWIB(item.returnedAt)} · Penjualan{" "}
                                {item.saleNumber}
                              </p>
                              <p className="mt-1 text-sm text-on-surface-variant">
                                Oleh {item.returnedByName}
                              </p>
                            </div>
                            <StatusBadge kind="neutral">
                              {methodLabel(item.refundMethod)}
                            </StatusBadge>
                          </div>
                          <dl className="grid grid-cols-2 gap-3 border-t border-outline-variant pt-3 text-sm">
                            <div>
                              <dt className="text-xs text-on-surface-variant">
                                Nilai retur
                              </dt>
                              <dd className="mt-1 font-semibold tabular-nums text-on-surface">
                                {formatRupiah(item.refundTotal)}
                              </dd>
                            </div>
                            <div>
                              <dt className="text-xs text-on-surface-variant">
                                Piutang dikurangi
                              </dt>
                              <dd className="mt-1 tabular-nums text-on-surface">
                                {formatRupiah(item.creditReduction)}
                              </dd>
                            </div>
                            <div>
                              <dt className="text-xs text-on-surface-variant">
                                Dibayar keluar
                              </dt>
                              <dd className="mt-1 tabular-nums text-on-surface">
                                {formatRupiah(item.payoutAmount)}
                              </dd>
                            </div>
                            {!isCashier && item.lossAmount !== null ? (
                              <div>
                                <dt className="text-xs text-on-surface-variant">
                                  Kerugian
                                </dt>
                                <dd className="mt-1 font-semibold tabular-nums text-error">
                                  {formatRupiah(item.lossAmount)}
                                </dd>
                              </div>
                            ) : null}
                          </dl>
                          <Link
                            to={`/penjualan/retur/${item.returnId}`}
                            className="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
                          >
                            <Eye aria-hidden="true" size={17} />
                            Detail
                          </Link>
                        </Card>
                      </li>
                    ))}
                  </ul>
                </>
              ) : (
                <>
                  <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
                    <table className="w-full border-collapse text-left text-sm">
                      <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                        <tr>
                          {[
                            "Nomor",
                            "Penjualan",
                            "Waktu",
                            "Oleh",
                            "Nilai",
                            "Alasan",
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
                        {voidItems.map((item) => (
                          <tr
                            key={item.voidId}
                            className="hover:bg-surface-container-low"
                          >
                            <td className="whitespace-nowrap px-3 py-2">
                              <Link
                                to={`/penjualan/dibatalkan/${item.voidId}`}
                                className="inline-flex min-h-11 items-center font-mono text-xs font-semibold text-primary underline-offset-2 hover:underline"
                              >
                                {item.voidNumber}
                              </Link>
                            </td>
                            <td className="whitespace-nowrap px-3 py-2">
                              <Link
                                to={`/penjualan/${item.saleId}`}
                                className="inline-flex min-h-11 items-center font-mono text-xs font-semibold text-primary underline-offset-2 hover:underline"
                              >
                                {item.saleNumber}
                              </Link>
                            </td>
                            <td className="whitespace-nowrap px-3 py-2 tabular-nums">
                              {formatDateTimeWIB(item.voidedAt)}
                            </td>
                            <td className="px-3 py-2">{item.voidedByName}</td>
                            <td className="whitespace-nowrap px-3 py-2 font-semibold tabular-nums">
                              {formatRupiah(item.totalFinal)}
                            </td>
                            <td className="px-3 py-2">{item.reason}</td>
                            <td className="px-3 py-2">
                              <Link
                                to={`/penjualan/dibatalkan/${item.voidId}`}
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
                    {voidItems.map((item) => (
                      <li key={item.voidId}>
                        <Card className="space-y-3 p-4">
                          <div className="flex flex-wrap items-start justify-between gap-2">
                            <div className="min-w-0">
                              <h2 className="font-mono text-sm font-semibold text-on-surface">
                                {item.voidNumber}
                              </h2>
                              <p className="mt-1 text-xs tabular-nums text-on-surface-variant">
                                {formatDateTimeWIB(item.voidedAt)} · Penjualan{" "}
                                {item.saleNumber}
                              </p>
                              <p className="mt-1 text-xs text-on-surface-variant">
                                Oleh {item.voidedByName}
                              </p>
                            </div>
                            <StatusBadge kind="error">Dibatalkan</StatusBadge>
                          </div>
                          <p className="text-sm text-on-surface">
                            Alasan: {item.reason}
                          </p>
                          <dl className="grid grid-cols-2 gap-3 border-t border-outline-variant pt-3 text-sm">
                            <div>
                              <dt className="text-xs text-on-surface-variant">
                                Nilai transaksi
                              </dt>
                              <dd className="mt-1 font-semibold tabular-nums text-on-surface">
                                {formatRupiah(item.totalFinal)}
                              </dd>
                            </div>
                            <div>
                              <dt className="text-xs text-on-surface-variant">
                                Tunai dikembalikan
                              </dt>
                              <dd className="mt-1 tabular-nums text-on-surface">
                                {formatRupiah(item.cashRefund)}
                              </dd>
                            </div>
                            <div>
                              <dt className="text-xs text-on-surface-variant">
                                Non-tunai dikembalikan
                              </dt>
                              <dd className="mt-1 tabular-nums text-on-surface">
                                {formatRupiah(item.nonCashRefund)}
                              </dd>
                            </div>
                            <div>
                              <dt className="text-xs text-on-surface-variant">
                                Piutang dibatalkan
                              </dt>
                              <dd className="mt-1 tabular-nums text-on-surface">
                                {formatRupiah(item.creditCancelled)}
                              </dd>
                            </div>
                          </dl>
                          <Link
                            to={`/penjualan/dibatalkan/${item.voidId}`}
                            className="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
                          >
                            <Eye aria-hidden="true" size={17} />
                            Detail
                          </Link>
                        </Card>
                      </li>
                    ))}
                  </ul>
                </>
              )}

              <div className="flex flex-wrap items-center justify-between gap-3">
                <p className="text-sm text-on-surface-variant">
                  Menampilkan {offset + 1}–{offset + itemCount} dari {total}{" "}
                  {itemNoun}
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
                    Berikutnya
                    <ChevronRight aria-hidden="true" size={16} />
                  </Button>
                </div>
              </div>
            </>
          )}
        </>
      )}
    </section>
  );
}
