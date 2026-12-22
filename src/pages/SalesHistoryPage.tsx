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
  type SaleListPage,
} from "../services/saleService";
import {
  SaleReturnServiceError,
  saleReturnList,
  saleVoidList,
  type SaleReturnListPage,
  type SaleVoidListPage,
} from "../services/saleReturnService";
import { formatDateTimeWIB, formatRupiah } from "../utils/formatters";
import { errorMessage, isPositiveMoney, methodLabel } from "./saleReturnShared";
import { CashierSessionRequired } from "./ReceivablesPage";

const CASHIER_PAGE_SIZE = 10;
const ADMIN_PAGE_SIZE = 20;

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

/**
 * Riwayat penjualan: KASIR melihat "Transaksi Anda dalam 7 hari terakhir"
 * (daftar kartu + paginasi), OWNER/ADMIN melihat tabel dengan filter tanggal,
 * kasir, dan pelanggan. Tab Retur & Dibatalkan tersedia untuk semua peran;
 * data kerugian/HPP/batch hanya ditampilkan untuk manajer dan hanya tersedia
 * bila server mengirimkannya.
 */
export function SalesHistoryPage() {
  const { user } = useAuth();
  const isCashier = user?.role === "CASHIER";
  const [searchParams] = useSearchParams();
  const rawTab = searchParams.get("tab");
  const activeTab: HistoryTab =
    rawTab === "retur" || rawTab === "dibatalkan" ? rawTab : "penjualan";

  return isCashier ? (
    <CashierHistory key={activeTab} activeTab={activeTab} />
  ) : (
    <AdminHistory key={activeTab} activeTab={activeTab} />
  );
}

/* -------------------------------------------------------------------------- */
/* KASIR                                                                      */
/* -------------------------------------------------------------------------- */

function CashierHistory({ activeTab }: { activeTab: HistoryTab }) {
  const { active: activeSession } = useCashierSession();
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
      <HistoryTabs active={activeTab} />
      {activeTab === "penjualan" ? (
        <CashierSalesTab />
      ) : !activeSession ? (
        <CashierSessionRequired />
      ) : activeTab === "retur" ? (
        <CashierReturnsTab />
      ) : (
        <CashierVoidsTab />
      )}
    </section>
  );
}

function CashierSalesTab() {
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
        setErrorCode(
          cause instanceof SaleServiceError ? (cause.code ?? null) : null,
        );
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

  if (loading) {
    return (
      <div
        role="status"
        aria-label="Memuat riwayat penjualan"
        className="space-y-3"
      >
        <Skeleton className="h-28 w-full" />
        <Skeleton className="h-28 w-full" />
        <Skeleton className="h-28 w-full" />
      </div>
    );
  }

  if (error) {
    return errorCode === "AUTH2" ? (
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
    );
  }

  if (items.length === 0) {
    return (
      <Card>
        <EmptyState
          title="Belum ada transaksi dalam 7 hari terakhir."
          description="Transaksi yang Anda simpan akan muncul di sini."
        />
      </Card>
    );
  }

  return (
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
                  {item.status === "VOIDED" ? (
                    <StatusBadge kind="error">Dibatalkan</StatusBadge>
                  ) : null}
                  {returnStatusBadge(item.returnStatus)}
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
  );
}

function CashierReturnsTab() {
  const handleSessionError = useCashierSessionGuard();
  const { active: activeSession } = useCashierSession();
  const sessionId = activeSession?.sessionId ?? null;
  const sessionEpoch =
    activeSession == null ? null : String(activeSession.epoch);
  const [page, setPage] = useState<SaleReturnListPage | null>(null);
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
    void saleReturnList({
      limit: CASHIER_PAGE_SIZE,
      offset,
      cashierSession: activeSession
        ? {
            cashierSessionId: activeSession.sessionId,
            epoch: activeSession.epoch,
          }
        : null,
    })
      .then((result) => {
        if (active) setPage(result);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        if (handleSessionError(cause)) return;
        setPage(null);
        setError(errorMessage(cause, "Gagal memuat daftar retur."));
        setErrorCode(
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
  }, [offset, reloadTick, handleSessionError, sessionId, sessionEpoch]);

  const items = page?.items ?? [];
  const total = page?.total ?? 0;
  const hasPrev = offset > 0;
  const hasNext = page ? offset + CASHIER_PAGE_SIZE < page.total : false;

  if (loading) {
    return (
      <div role="status" aria-label="Memuat daftar retur" className="space-y-3">
        <Skeleton className="h-28 w-full" />
        <Skeleton className="h-28 w-full" />
      </div>
    );
  }

  if (error) {
    return errorCode === "AUTH2" ? (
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
    );
  }

  if (items.length === 0) {
    return (
      <Card>
        <EmptyState
          title="Belum ada retur."
          description="Retur penjualan yang Anda simpan dalam 7 hari terakhir akan muncul di sini."
        />
      </Card>
    );
  }

  return (
    <>
      <ul role="list" className="space-y-3">
        {items.map((item) => (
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

      <div className="flex flex-wrap items-center justify-between gap-3">
        <p className="text-sm text-on-surface-variant">
          Menampilkan {offset + 1}–{offset + items.length} dari {total} retur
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
  );
}

function CashierVoidsTab() {
  const handleSessionError = useCashierSessionGuard();
  const { active: activeSession } = useCashierSession();
  const sessionId = activeSession?.sessionId ?? null;
  const sessionEpoch =
    activeSession == null ? null : String(activeSession.epoch);
  const [page, setPage] = useState<SaleVoidListPage | null>(null);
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
    void saleVoidList({
      limit: CASHIER_PAGE_SIZE,
      offset,
      cashierSession: activeSession
        ? {
            cashierSessionId: activeSession.sessionId,
            epoch: activeSession.epoch,
          }
        : null,
    })
      .then((result) => {
        if (active) setPage(result);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        if (handleSessionError(cause)) return;
        setPage(null);
        setError(errorMessage(cause, "Gagal memuat daftar pembatalan."));
        setErrorCode(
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
  }, [offset, reloadTick, handleSessionError, sessionId, sessionEpoch]);

  const items = page?.items ?? [];
  const total = page?.total ?? 0;
  const hasPrev = offset > 0;
  const hasNext = page ? offset + CASHIER_PAGE_SIZE < page.total : false;

  if (loading) {
    return (
      <div
        role="status"
        aria-label="Memuat daftar pembatalan"
        className="space-y-3"
      >
        <Skeleton className="h-28 w-full" />
        <Skeleton className="h-28 w-full" />
      </div>
    );
  }

  if (error) {
    return errorCode === "AUTH2" ? (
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
    );
  }

  if (items.length === 0) {
    return (
      <Card>
        <EmptyState
          title="Belum ada transaksi dibatalkan."
          description="Transaksi yang Anda batalkan dalam 7 hari terakhir akan muncul di sini."
        />
      </Card>
    );
  }

  return (
    <>
      <ul role="list" className="space-y-3">
        {items.map((item) => (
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
              <p className="text-sm text-on-surface">Alasan: {item.reason}</p>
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

      <div className="flex flex-wrap items-center justify-between gap-3">
        <p className="text-sm text-on-surface-variant">
          Menampilkan {offset + 1}–{offset + items.length} dari {total}{" "}
          pembatalan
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
  );
}

/* -------------------------------------------------------------------------- */
/* ADMIN / OWNER                                                              */
/* -------------------------------------------------------------------------- */

function AdminHistory({ activeTab }: { activeTab: HistoryTab }) {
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
  const [offset, setOffset] = useState(0);
  const [reloadTick, setReloadTick] = useState(0);

  const rangeError =
    dateFrom !== "" && dateTo !== "" && dateFrom > dateTo
      ? "Tanggal awal tidak boleh setelah tanggal akhir."
      : null;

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
  }, [optionsReloadTick, activeTab]);

  useEffect(() => {
    if (rangeError) {
      setLoading(false);
      setSalesPage(null);
      setReturnsPage(null);
      setVoidsPage(null);
      setError(null);
      return;
    }
    let active = true;
    setLoading(true);
    setError(null);
    const request: Promise<unknown> =
      activeTab === "penjualan"
        ? saleList({
            from: dateFrom || null,
            to: dateTo || null,
            customerId: customerId || null,
            cashierUserId: cashierUserId || null,
            limit: ADMIN_PAGE_SIZE,
            offset,
          }).then((result) => {
            if (active) setSalesPage(result);
          })
        : activeTab === "retur"
          ? saleReturnList({
              from: dateFrom || null,
              to: dateTo || null,
              limit: ADMIN_PAGE_SIZE,
              offset,
            }).then((result) => {
              if (active) setReturnsPage(result);
            })
          : saleVoidList({
              from: dateFrom || null,
              to: dateTo || null,
              limit: ADMIN_PAGE_SIZE,
              offset,
            }).then((result) => {
              if (active) setVoidsPage(result);
            });
    void request
      .catch((cause: unknown) => {
        if (!active) return;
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
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [
    activeTab,
    dateFrom,
    dateTo,
    customerId,
    cashierUserId,
    offset,
    reloadTick,
    rangeError,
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
  const hasNext = offset + ADMIN_PAGE_SIZE < total;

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
    (activeTab === "penjualan" && (customerId !== "" || cashierUserId !== ""));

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
          Semua transaksi penjualan toko.
        </p>
      </div>

      <HistoryTabs active={activeTab} />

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
          {activeTab === "penjualan" ? (
            <>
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
        <Card>
          <ErrorState
            description={error}
            onRetry={() => setReloadTick((value) => value + 1)}
            retryLabel="Coba lagi"
          />
        </Card>
      ) : itemCount === 0 ? (
        <Card>
          {activeTab === "penjualan" ? (
            <EmptyState
              title="Belum ada penjualan."
              description="Transaksi penjualan akan muncul di sini."
            />
          ) : activeTab === "retur" ? (
            <EmptyState
              title="Belum ada retur."
              description="Retur penjualan akan muncul di sini."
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
                              <StatusBadge kind="error">Dibatalkan</StatusBadge>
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
                            {item.cashierUserName} ·{" "}
                            {item.customerName ?? "Umum"}
                          </p>
                        </div>
                        <div className="flex flex-wrap gap-2">
                          {item.status === "VOIDED" ? (
                            <StatusBadge kind="error">Dibatalkan</StatusBadge>
                          ) : null}
                          {returnStatusBadge(item.returnStatus)}
                          {isPositiveMoney(item.creditAmount) ? (
                            <StatusBadge kind="warning">Kredit</StatusBadge>
                          ) : null}
                          {item.hasBelowCost ? (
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
            </>
          ) : activeTab === "retur" ? (
            <div className="overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest">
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
                      "Kerugian",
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
                      <td className="px-3 py-2">{item.returnedByName}</td>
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
                      <td className="whitespace-nowrap px-3 py-2 font-semibold tabular-nums text-error">
                        {item.lossAmount !== null
                          ? formatRupiah(item.lossAmount)
                          : "—"}
                      </td>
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
          ) : (
            <div className="overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest">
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
