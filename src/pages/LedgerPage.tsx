import { useEffect, useState, type ChangeEvent } from "react";
import { Link, useNavigate, useSearchParams } from "react-router-dom";
import {
  AlertTriangle,
  BookOpen,
  CheckCircle2,
  ChevronLeft,
  ChevronRight,
  Eye,
  FileText,
  List,
  Scale,
} from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { AccessDenied } from "../components/ui/AccessDenied";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { DateField } from "../components/ui/DateField";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { SelectField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  LedgerServiceError,
  accountLedger,
  accountList,
  journalList,
  trialBalance,
  type AccountLedgerResult,
  type JournalListPage,
  type LedgerAccount,
  type TrialBalanceResult,
} from "../services/ledgerService";
import { isoToDisplayDate } from "../utils/dates";
import { formatRupiah } from "../utils/formatters";
import { errorMessage } from "./saleReturnShared";
import {
  SOURCE_TYPE_OPTIONS,
  accountTypeLabel,
  isZeroMoney,
  monthStartIso,
  normalBalanceLabel,
  sourceTypeLabel,
  todayWibIso,
  useDebouncedValue,
} from "./ledgerShared";

const PAGE_SIZE = 50;

type LedgerTab = "jurnal" | "buku-besar" | "neraca-saldo" | "akun";

const TABS: Array<{ key: LedgerTab; label: string; icon: typeof FileText }> = [
  { key: "jurnal", label: "Jurnal", icon: FileText },
  { key: "buku-besar", label: "Buku Besar", icon: BookOpen },
  { key: "neraca-saldo", label: "Neraca Saldo", icon: Scale },
  { key: "akun", label: "Daftar Akun", icon: List },
];

function parseTab(raw: string | null): LedgerTab {
  if (
    raw === "buku-besar" ||
    raw === "neraca-saldo" ||
    raw === "akun" ||
    raw === "jurnal"
  ) {
    return raw;
  }
  return "jurnal";
}

/**
 * Halaman baca buku besar (Tahap 9a-2). Read-only untuk OWNER dan ADMIN;
 * kasir tidak melihat menu dan rute menolaknya sebelum memanggil layanan.
 */
export function LedgerPage() {
  const { user } = useAuth();
  const [searchParams] = useSearchParams();
  const canRead = user?.role === "OWNER" || user?.role === "ADMIN";

  if (!canRead) {
    return (
      <AccessDenied description="Hanya Owner atau Admin yang dapat melihat data keuangan." />
    );
  }

  const activeTab = parseTab(searchParams.get("tab"));

  return (
    <section
      className="mx-auto max-w-6xl space-y-5"
      aria-labelledby="ledger-page-title"
    >
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div className="min-w-0">
          <div className="flex items-center gap-2">
            <BookOpen aria-hidden="true" className="text-primary" size={22} />
            <h1
              id="ledger-page-title"
              className="text-2xl font-semibold text-on-surface"
            >
              Keuangan
            </h1>
          </div>
          <p className="mt-2 text-sm text-on-surface-variant">
            Buku besar, jurnal umum, neraca saldo, dan daftar akun.
          </p>
        </div>
      </div>

      <nav
        aria-label="Bagian keuangan"
        className="flex flex-wrap gap-1.5"
      >
        {TABS.map((tab) => {
          const Icon = tab.icon;
          const active = activeTab === tab.key;
          return (
            <Link
              key={tab.key}
              to={`/keuangan?tab=${tab.key}`}
              aria-current={active ? "page" : undefined}
              className={[
                "inline-flex min-h-11 items-center gap-2 rounded-sm px-3 text-sm font-semibold lg:min-h-0 lg:py-1.5",
                active
                  ? "bg-primary text-on-primary"
                  : "border border-outline-variant bg-surface-container-lowest text-on-surface hover:bg-surface-container-low",
              ].join(" ")}
            >
              <Icon aria-hidden="true" size={16} />
              {tab.label}
            </Link>
          );
        })}
      </nav>

      {activeTab === "jurnal" ? <JurnalTab /> : null}
      {activeTab === "buku-besar" ? <BukuBesarTab /> : null}
      {activeTab === "neraca-saldo" ? <NeracaSaldoTab /> : null}
      {activeTab === "akun" ? <AkunTab /> : null}
    </section>
  );
}

function LedgerSwitch({
  label,
  checked,
  onChange,
}: {
  label: string;
  checked: boolean;
  onChange: (checked: boolean) => void;
}) {
  return (
    <button
      type="button"
      role="switch"
      aria-checked={checked}
      onClick={() => onChange(!checked)}
      className="inline-flex min-h-11 items-center gap-3 rounded-sm text-left text-sm font-medium text-on-surface"
    >
      <span
        aria-hidden="true"
        className={`relative inline-flex h-6 w-11 shrink-0 items-center rounded-full transition-colors ${
          checked ? "bg-primary" : "bg-outline-variant"
        }`}
      >
        <span
          className={`inline-block size-5 rounded-full bg-surface-container-lowest shadow transition-transform ${
            checked ? "translate-x-5" : "translate-x-0.5"
          }`}
        />
      </span>
      <span>{label}</span>
    </button>
  );
}

function LedgerError({
  message,
  code,
  onRetry,
}: {
  message: string;
  code: string | null;
  onRetry: () => void;
}) {
  const navigate = useNavigate();
  if (code === "AUTH2") {
    return (
      <AccessDenied
        description={message}
        onBack={() => navigate("/")}
      />
    );
  }
  return (
    <Card>
      <ErrorState
        description={message}
        onRetry={onRetry}
        retryLabel="Muat ulang"
      />
    </Card>
  );
}

function LedgerPagination({
  offset,
  count,
  total,
  noun,
  loading,
  onPrev,
  onNext,
}: {
  offset: number;
  count: number;
  total: number;
  noun: string;
  loading: boolean;
  onPrev: () => void;
  onNext: () => void;
}) {
  const hasPrev = offset > 0;
  const hasNext = offset + count < total;
  return (
    <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
      <p className="text-sm text-on-surface-variant" role="status">
        Menampilkan {count === 0 ? 0 : offset + 1}–{offset + count} dari {total}{" "}
        {noun}
      </p>
      <div className="flex gap-2">
        <Button
          variant="outlined"
          disabled={!hasPrev || loading}
          onClick={onPrev}
        >
          <ChevronLeft aria-hidden="true" size={16} />
          Sebelumnya
        </Button>
        <Button
          variant="outlined"
          disabled={!hasNext || loading}
          onClick={onNext}
        >
          Selanjutnya
          <ChevronRight aria-hidden="true" size={16} />
        </Button>
      </div>
    </div>
  );
}

// ---------------------------------------------------------------------------
// Tab Jurnal
// ---------------------------------------------------------------------------

function JurnalTab() {
  const today = todayWibIso();
  const [dateFrom, setDateFrom] = useState(() => monthStartIso(today));
  const [dateTo, setDateTo] = useState(() => today);
  const [sourceType, setSourceType] = useState("");
  const [accountCode, setAccountCode] = useState("");
  const [accounts, setAccounts] = useState<LedgerAccount[]>([]);
  const [accountsError, setAccountsError] = useState<string | null>(null);

  const [page, setPage] = useState<JournalListPage | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [errorCode, setErrorCode] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

  const debouncedFrom = useDebouncedValue(dateFrom);
  const debouncedTo = useDebouncedValue(dateTo);
  const debouncedSource = useDebouncedValue(sourceType);
  const debouncedAccount = useDebouncedValue(accountCode);
  const filterKey = `${debouncedFrom}|${debouncedTo}|${debouncedSource}|${debouncedAccount}`;
  const [pageOffset, setPageOffset] = useState(() => ({
    key: filterKey,
    offset: 0,
  }));
  const offset = pageOffset.key === filterKey ? pageOffset.offset : 0;

  const rangeError =
    dateFrom !== "" && dateTo !== "" && dateFrom > dateTo
      ? "Tanggal awal tidak boleh setelah tanggal akhir."
      : undefined;
  const debouncedRangeInvalid =
    debouncedFrom !== "" && debouncedTo !== "" && debouncedFrom > debouncedTo;

  useEffect(() => {
    let active = true;
    setAccountsError(null);
    void accountList({ includeInactive: true })
      .then((result) => {
        if (active) setAccounts(result.items);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        setAccounts([]);
        setAccountsError(
          errorMessage(cause, "Gagal memuat daftar akun untuk filter."),
        );
      });
    return () => {
      active = false;
    };
  }, [reloadTick]);

  useEffect(() => {
    if (debouncedRangeInvalid) {
      setPage(null);
      setLoading(false);
      setError(null);
      setErrorCode(null);
      return;
    }
    let active = true;
    setLoading(true);
    setError(null);
    setErrorCode(null);
    void journalList({
      dateFrom: debouncedFrom || null,
      dateTo: debouncedTo || null,
      sourceType: debouncedSource || null,
      accountCode: debouncedAccount || null,
      limit: PAGE_SIZE,
      offset,
    })
      .then((result) => {
        if (active) setPage(result);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        setPage(null);
        setError(errorMessage(cause, "Gagal memuat daftar jurnal."));
        setErrorCode(
          cause instanceof LedgerServiceError ? (cause.code ?? null) : null,
        );
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [
    debouncedFrom,
    debouncedTo,
    debouncedSource,
    debouncedAccount,
    debouncedRangeInvalid,
    offset,
    reloadTick,
  ]);

  const items = page?.items ?? [];
  const total = page?.total ?? 0;

  return (
    <div className="space-y-5">
      <Card className="space-y-4">
        <h2 className="text-lg font-semibold text-on-surface">Jurnal Umum</h2>
        <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
          <DateField
            label="Dari tanggal"
            value={dateFrom}
            onChange={setDateFrom}
          />
          <DateField
            label="Sampai tanggal"
            value={dateTo}
            error={rangeError}
            onChange={setDateTo}
          />
          <SelectField
            label="Jenis sumber"
            value={sourceType}
            onChange={(event: ChangeEvent<HTMLSelectElement>) =>
              setSourceType(event.currentTarget.value)
            }
          >
            <option value="">Semua</option>
            {SOURCE_TYPE_OPTIONS.map((option) => (
              <option key={option} value={option}>
                {sourceTypeLabel(option)}
              </option>
            ))}
          </SelectField>
          <SelectField
            label="Akun"
            value={accountCode}
            helperText={
              accountsError ??
              (accounts.length === 0 ? "Belum ada akun untuk filter." : undefined)
            }
            onChange={(event: ChangeEvent<HTMLSelectElement>) =>
              setAccountCode(event.currentTarget.value)
            }
          >
            <option value="">Semua akun</option>
            {accounts.map((account) => (
              <option key={account.code} value={account.code}>
                {account.code} — {account.name}
              </option>
            ))}
          </SelectField>
        </div>
        <p className="text-sm text-on-surface-variant" role="status">
          Total jurnal:{" "}
          <span className="font-semibold tabular-nums text-on-surface">
            {total}
          </span>
        </p>
      </Card>

      {loading ? (
        <Card role="status" aria-label="Memuat daftar jurnal">
          <Skeleton lines={5} />
        </Card>
      ) : error ? (
        <LedgerError
          message={error}
          code={errorCode}
          onRetry={() => setReloadTick((value) => value + 1)}
        />
      ) : rangeError ? (
        <Card>
          <EmptyState
            title="Rentang tanggal tidak valid"
            description="Tanggal awal tidak boleh setelah tanggal akhir."
          />
        </Card>
      ) : items.length === 0 ? (
        <Card>
          <EmptyState
            title="Belum ada jurnal"
            description="Tidak ada jurnal yang cocok dengan filter tanggal, sumber, dan akun tersebut."
          />
        </Card>
      ) : (
        <>
          <div className="hidden rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
            <table className="w-full table-fixed border-collapse text-left text-sm">
              <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                <tr>
                  <th
                    scope="col"
                    className="w-[19%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                  >
                    Nomor
                  </th>
                  <th
                    scope="col"
                    className="w-[12%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                  >
                    Tanggal
                  </th>
                  <th
                    scope="col"
                    className="w-[31%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                  >
                    Deskripsi
                  </th>
                  <th
                    scope="col"
                    className="w-[13%] border-b border-r border-outline-variant px-3 py-2.5 text-right font-medium"
                  >
                    Debit
                  </th>
                  <th
                    scope="col"
                    className="w-[13%] border-b border-r border-outline-variant px-3 py-2.5 text-right font-medium"
                  >
                    Kredit
                  </th>
                  <th
                    scope="col"
                    className="sticky right-0 w-24 border-b border-outline-variant bg-surface-container-low px-3 py-2.5 font-medium"
                  >
                    Aksi
                  </th>
                </tr>
              </thead>
              <tbody className="[&>tr:last-child>td]:border-b-0">
                {items.map((item) => (
                  <tr
                    key={item.entryId}
                    className="group align-top hover:bg-surface-container-low"
                  >
                    <td className="border-b border-r border-outline-variant px-3 py-2.5">
                      <Link
                        to={`/keuangan/jurnal/${item.entryId}`}
                        className="break-words font-mono text-xs font-semibold text-primary hover:underline"
                      >
                        {item.journalNumber}
                      </Link>
                      {item.isReversal || item.isReversed ? (
                        <div className="mt-1.5 flex flex-wrap gap-1">
                          {item.isReversal ? (
                            <StatusBadge kind="warning" className="min-h-6 px-2 text-[11px]">
                              Pembalik
                            </StatusBadge>
                          ) : null}
                          {item.isReversed ? (
                            <StatusBadge kind="neutral" className="min-h-6 px-2 text-[11px]">
                              Dibalik
                            </StatusBadge>
                          ) : null}
                        </div>
                      ) : null}
                    </td>
                    <td className="whitespace-nowrap border-b border-r border-outline-variant px-3 py-2.5 text-xs tabular-nums">
                      {isoToDisplayDate(item.entryDate) || item.entryDate}
                    </td>
                    <td className="border-b border-r border-outline-variant px-3 py-2.5">
                      <p className="break-words text-sm text-on-surface">
                        {item.description}
                      </p>
                      <p className="mt-1 break-words text-xs text-on-surface-variant">
                        Sumber: {sourceTypeLabel(item.sourceType)}
                      </p>
                    </td>
                    <td className="whitespace-nowrap border-b border-r border-outline-variant px-3 py-2.5 text-right text-xs tabular-nums">
                      {formatRupiah(item.totalDebit)}
                    </td>
                    <td className="whitespace-nowrap border-b border-r border-outline-variant px-3 py-2.5 text-right text-xs tabular-nums">
                      {formatRupiah(item.totalCredit)}
                    </td>
                    <td className="sticky right-0 border-b border-outline-variant bg-surface-container-lowest px-2 py-2 group-hover:bg-surface-container-low">
                      <Link
                        to={`/keuangan/jurnal/${item.entryId}`}
                        className="inline-flex min-h-11 items-center gap-1.5 rounded-sm border border-outline-variant bg-surface-container-lowest px-2 text-xs font-semibold text-on-surface hover:bg-surface-container-low"
                      >
                        <Eye aria-hidden="true" size={15} />
                        Lihat
                      </Link>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <div className="space-y-3 lg:hidden">
            {items.map((item) => (
              <Card key={item.entryId} className="space-y-3 p-4 text-sm">
                <div className="flex flex-wrap items-start justify-between gap-2">
                  <Link
                    to={`/keuangan/jurnal/${item.entryId}`}
                    className="break-words font-mono text-sm font-semibold text-primary hover:underline"
                  >
                    {item.journalNumber}
                  </Link>
                  <div className="flex flex-wrap gap-1">
                    {item.isReversal ? (
                      <StatusBadge kind="warning">Pembalik</StatusBadge>
                    ) : null}
                    {item.isReversed ? (
                      <StatusBadge kind="neutral">Dibalik</StatusBadge>
                    ) : null}
                  </div>
                </div>
                <p className="text-xs tabular-nums text-on-surface-variant">
                  {isoToDisplayDate(item.entryDate) || item.entryDate} · Sumber:{" "}
                  {sourceTypeLabel(item.sourceType)}
                </p>
                <p className="break-words text-on-surface">{item.description}</p>
                <dl className="grid grid-cols-2 gap-3 border-t border-outline-variant pt-3">
                  <div className="min-w-0">
                    <dt className="text-xs text-on-surface-variant">Debit</dt>
                    <dd className="mt-1 break-words font-semibold tabular-nums text-on-surface">
                      {formatRupiah(item.totalDebit)}
                    </dd>
                  </div>
                  <div className="min-w-0">
                    <dt className="text-xs text-on-surface-variant">Kredit</dt>
                    <dd className="mt-1 break-words font-semibold tabular-nums text-on-surface">
                      {formatRupiah(item.totalCredit)}
                    </dd>
                  </div>
                </dl>
                <Link
                  to={`/keuangan/jurnal/${item.entryId}`}
                  className="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
                >
                  <Eye aria-hidden="true" size={16} />
                  Lihat Jurnal
                </Link>
              </Card>
            ))}
          </div>

          <LedgerPagination
            offset={offset}
            count={items.length}
            total={total}
            noun="jurnal"
            loading={loading}
            onPrev={() =>
              setPageOffset({
                key: filterKey,
                offset: Math.max(0, offset - PAGE_SIZE),
              })
            }
            onNext={() =>
              setPageOffset({ key: filterKey, offset: offset + PAGE_SIZE })
            }
          />
        </>
      )}
    </div>
  );
}

// ---------------------------------------------------------------------------
// Tab Buku Besar
// ---------------------------------------------------------------------------

function BukuBesarTab() {
  const [searchParams, setSearchParams] = useSearchParams();
  const today = todayWibIso();

  const [accountCode, setAccountCode] = useState(
    () => searchParams.get("akun") ?? "",
  );
  const [dateFrom, setDateFrom] = useState(
    () => searchParams.get("from") || monthStartIso(today),
  );
  const [dateTo, setDateTo] = useState(
    () => searchParams.get("to") || today,
  );
  const [accounts, setAccounts] = useState<LedgerAccount[]>([]);
  const [accountsError, setAccountsError] = useState<string | null>(null);

  const [result, setResult] = useState<AccountLedgerResult | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [errorCode, setErrorCode] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

  const debouncedAccount = useDebouncedValue(accountCode);
  const debouncedFrom = useDebouncedValue(dateFrom);
  const debouncedTo = useDebouncedValue(dateTo);
  const filterKey = `${debouncedAccount}|${debouncedFrom}|${debouncedTo}`;
  const [pageOffset, setPageOffset] = useState(() => ({
    key: filterKey,
    offset: 0,
  }));
  const offset = pageOffset.key === filterKey ? pageOffset.offset : 0;

  const rangeError =
    dateFrom !== "" && dateTo !== "" && dateFrom > dateTo
      ? "Tanggal awal tidak boleh setelah tanggal akhir."
      : undefined;
  const missingDate = dateFrom === "" || dateTo === "";
  const dateInvalid = missingDate || Boolean(rangeError);

  const writeParams = (patch: {
    akun?: string;
    from?: string;
    to?: string;
  }) => {
    setSearchParams(
      (previous) => {
        const params = new URLSearchParams(previous);
        params.set("tab", "buku-besar");
        if (patch.akun !== undefined) {
          if (patch.akun) params.set("akun", patch.akun);
          else params.delete("akun");
        }
        if (patch.from !== undefined) {
          if (patch.from) params.set("from", patch.from);
          else params.delete("from");
        }
        if (patch.to !== undefined) {
          if (patch.to) params.set("to", patch.to);
          else params.delete("to");
        }
        return params;
      },
      { replace: true },
    );
  };

  useEffect(() => {
    let active = true;
    setAccountsError(null);
    void accountList({ includeInactive: true })
      .then((res) => {
        if (!active) return;
        setAccounts(res.items);
        if (accountCode === "" && res.items.length > 0) {
          const first = res.items[0].code;
          setAccountCode(first);
          setSearchParams(
            (previous) => {
              const params = new URLSearchParams(previous);
              params.set("tab", "buku-besar");
              params.set("akun", first);
              return params;
            },
            { replace: true },
          );
        }
      })
      .catch((cause: unknown) => {
        if (!active) return;
        setAccounts([]);
        setAccountsError(
          errorMessage(cause, "Gagal memuat daftar akun."),
        );
      });
    return () => {
      active = false;
    };
    // Effect hanya memuat daftar akun; nilai awal accountCode cukup dari URL.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [reloadTick]);

  const debouncedRangeInvalid =
    debouncedFrom !== "" &&
    debouncedTo !== "" &&
    debouncedFrom > debouncedTo;
  const canRequest =
    debouncedAccount !== "" &&
    debouncedFrom !== "" &&
    debouncedTo !== "" &&
    !debouncedRangeInvalid;

  useEffect(() => {
    if (!canRequest) {
      setResult(null);
      setLoading(false);
      setError(null);
      setErrorCode(null);
      return;
    }
    let active = true;
    setLoading(true);
    setError(null);
    setErrorCode(null);
    void accountLedger({
      accountCode: debouncedAccount,
      dateFrom: debouncedFrom,
      dateTo: debouncedTo,
      limit: PAGE_SIZE,
      offset,
    })
      .then((res) => {
        if (active) setResult(res);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        setResult(null);
        setError(errorMessage(cause, "Gagal memuat buku besar akun."));
        setErrorCode(
          cause instanceof LedgerServiceError ? (cause.code ?? null) : null,
        );
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [
    canRequest,
    debouncedAccount,
    debouncedFrom,
    debouncedTo,
    offset,
    reloadTick,
  ]);

  const items = result?.items ?? [];
  const total = result?.total ?? 0;

  return (
    <div className="space-y-5">
      <Card className="space-y-4">
        <h2 className="text-lg font-semibold text-on-surface">Buku Besar</h2>
        <div className="grid gap-3 sm:grid-cols-3">
          <SelectField
            label="Akun"
            value={accountCode}
            helperText={accountsError ?? undefined}
            onChange={(event: ChangeEvent<HTMLSelectElement>) => {
              const next = event.currentTarget.value;
              setAccountCode(next);
              writeParams({ akun: next });
            }}
          >
            <option value="">Pilih akun</option>
            {accounts.map((account) => (
              <option key={account.code} value={account.code}>
                {account.code} — {account.name}
              </option>
            ))}
          </SelectField>
          <DateField
            label="Dari tanggal"
            value={dateFrom}
            required
            error={
              dateFrom === "" ? "Tanggal awal wajib diisi." : undefined
            }
            onChange={(iso) => {
              setDateFrom(iso);
              writeParams({ from: iso });
            }}
          />
          <DateField
            label="Sampai tanggal"
            value={dateTo}
            required
            error={
              dateTo === ""
                ? "Tanggal akhir wajib diisi."
                : rangeError
            }
            onChange={(iso) => {
              setDateTo(iso);
              writeParams({ to: iso });
            }}
          />
        </div>
      </Card>

      {accountsError && accounts.length === 0 && !loading ? (
        <LedgerError
          message={accountsError}
          code={null}
          onRetry={() => setReloadTick((value) => value + 1)}
        />
      ) : dateInvalid ? (
        <Card>
          <EmptyState
            title="Rentang tanggal belum lengkap"
            description={
              rangeError ??
              "Tanggal awal dan tanggal akhir wajib diisi untuk membaca buku besar."
            }
          />
        </Card>
      ) : accountCode === "" ? (
        <Card>
          <EmptyState
            title="Pilih akun"
            description="Pilih akun untuk menampilkan mutasi dan saldo buku besar."
          />
        </Card>
      ) : loading ? (
        <Card role="status" aria-label="Memuat buku besar akun">
          <Skeleton lines={5} />
        </Card>
      ) : error ? (
        <LedgerError
          message={error}
          code={errorCode}
          onRetry={() => setReloadTick((value) => value + 1)}
        />
      ) : result ? (
        <>
          <Card className="space-y-4">
            <div className="flex flex-wrap items-start justify-between gap-3">
              <div className="min-w-0">
                <h3 className="break-words text-base font-semibold text-on-surface">
                  {result.accountCode} — {result.accountName}
                </h3>
                <p className="mt-1 text-xs text-on-surface-variant">
                  {accountTypeLabel(result.accountType)} · Saldo normal{" "}
                  {normalBalanceLabel(result.normalBalance)} · Periode{" "}
                  {isoToDisplayDate(result.from) || result.from} s.d.{" "}
                  {isoToDisplayDate(result.to) || result.to}
                </p>
              </div>
            </div>
            <dl className="grid grid-cols-2 gap-3 text-sm lg:grid-cols-4">
              <div className="min-w-0">
                <dt className="text-xs text-on-surface-variant">
                  Saldo awal
                </dt>
                <dd className="mt-1 break-words font-semibold tabular-nums text-on-surface">
                  {formatRupiah(result.openingBalance)}
                </dd>
              </div>
              <div className="min-w-0">
                <dt className="text-xs text-on-surface-variant">
                  Total debit
                </dt>
                <dd className="mt-1 break-words tabular-nums text-on-surface">
                  {formatRupiah(result.periodDebit)}
                </dd>
              </div>
              <div className="min-w-0">
                <dt className="text-xs text-on-surface-variant">
                  Total kredit
                </dt>
                <dd className="mt-1 break-words tabular-nums text-on-surface">
                  {formatRupiah(result.periodCredit)}
                </dd>
              </div>
              <div className="min-w-0">
                <dt className="text-xs text-on-surface-variant">
                  Saldo akhir
                </dt>
                <dd className="mt-1 break-words font-semibold tabular-nums text-on-surface">
                  {formatRupiah(result.closingBalance)}
                </dd>
              </div>
            </dl>
          </Card>

          {items.length === 0 ? (
            <Card>
              <EmptyState
                title="Belum ada mutasi"
                description="Tidak ada mutasi akun pada rentang tanggal tersebut."
              />
            </Card>
          ) : (
            <>
              <div className="hidden rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
                <table className="w-full table-fixed border-collapse text-left text-sm">
                  <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                    <tr>
                      <th
                        scope="col"
                        className="w-[11%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                      >
                        Tanggal
                      </th>
                      <th
                        scope="col"
                        className="w-[19%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                      >
                        Nomor Jurnal
                      </th>
                      <th
                        scope="col"
                        className="w-[30%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                      >
                        Deskripsi
                      </th>
                      <th
                        scope="col"
                        className="w-[13%] border-b border-r border-outline-variant px-3 py-2.5 text-right font-medium"
                      >
                        Debit
                      </th>
                      <th
                        scope="col"
                        className="w-[13%] border-b border-r border-outline-variant px-3 py-2.5 text-right font-medium"
                      >
                        Kredit
                      </th>
                      <th
                        scope="col"
                        className="w-[14%] border-b border-outline-variant px-3 py-2.5 text-right font-medium"
                      >
                        Saldo
                      </th>
                    </tr>
                  </thead>
                  <tbody className="[&>tr:last-child>td]:border-b-0">
                    {items.map((item) => (
                      <tr
                        key={`${item.entryId}-${item.lineNo}`}
                        className="align-top hover:bg-surface-container-low"
                      >
                        <td className="whitespace-nowrap border-b border-r border-outline-variant px-3 py-2.5 text-xs tabular-nums">
                          {isoToDisplayDate(item.entryDate) || item.entryDate}
                        </td>
                        <td className="border-b border-r border-outline-variant px-3 py-2.5">
                          <Link
                            to={`/keuangan/jurnal/${item.entryId}`}
                            className="break-words font-mono text-xs font-semibold text-primary hover:underline"
                          >
                            {item.journalNumber}
                          </Link>
                        </td>
                        <td className="border-b border-r border-outline-variant px-3 py-2.5">
                          <p className="break-words text-sm text-on-surface">
                            {item.description}
                          </p>
                          {item.memo ? (
                            <p className="mt-1 break-words text-xs text-on-surface-variant">
                              {item.memo}
                            </p>
                          ) : null}
                        </td>
                        <td className="whitespace-nowrap border-b border-r border-outline-variant px-3 py-2.5 text-right text-xs tabular-nums">
                          {formatRupiah(item.debit)}
                        </td>
                        <td className="whitespace-nowrap border-b border-r border-outline-variant px-3 py-2.5 text-right text-xs tabular-nums">
                          {formatRupiah(item.credit)}
                        </td>
                        <td className="whitespace-nowrap border-b border-outline-variant px-3 py-2.5 text-right text-xs font-semibold tabular-nums">
                          {formatRupiah(item.runningBalance)}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>

              <div className="space-y-3 lg:hidden">
                {items.map((item) => (
                  <Card
                    key={`${item.entryId}-${item.lineNo}`}
                    className="space-y-3 p-4 text-sm"
                  >
                    <div className="flex flex-wrap items-start justify-between gap-2">
                      <Link
                        to={`/keuangan/jurnal/${item.entryId}`}
                        className="break-words font-mono text-sm font-semibold text-primary hover:underline"
                      >
                        {item.journalNumber}
                      </Link>
                      <span className="text-xs tabular-nums text-on-surface-variant">
                        {isoToDisplayDate(item.entryDate) || item.entryDate}
                      </span>
                    </div>
                    <p className="break-words text-on-surface">
                      {item.description}
                    </p>
                    {item.memo ? (
                      <p className="break-words text-xs text-on-surface-variant">
                        {item.memo}
                      </p>
                    ) : null}
                    <dl className="grid grid-cols-3 gap-3 border-t border-outline-variant pt-3">
                      <div className="min-w-0">
                        <dt className="text-xs text-on-surface-variant">
                          Debit
                        </dt>
                        <dd className="mt-1 break-words text-xs tabular-nums text-on-surface">
                          {formatRupiah(item.debit)}
                        </dd>
                      </div>
                      <div className="min-w-0">
                        <dt className="text-xs text-on-surface-variant">
                          Kredit
                        </dt>
                        <dd className="mt-1 break-words text-xs tabular-nums text-on-surface">
                          {formatRupiah(item.credit)}
                        </dd>
                      </div>
                      <div className="min-w-0">
                        <dt className="text-xs text-on-surface-variant">
                          Saldo
                        </dt>
                        <dd className="mt-1 break-words text-xs font-semibold tabular-nums text-on-surface">
                          {formatRupiah(item.runningBalance)}
                        </dd>
                      </div>
                    </dl>
                  </Card>
                ))}
              </div>

              <LedgerPagination
                offset={offset}
                count={items.length}
                total={total}
                noun="mutasi"
                loading={loading}
                onPrev={() =>
                  setPageOffset({
                    key: filterKey,
                    offset: Math.max(0, offset - PAGE_SIZE),
                  })
                }
                onNext={() =>
                  setPageOffset({
                    key: filterKey,
                    offset: offset + PAGE_SIZE,
                  })
                }
              />
            </>
          )}
        </>
      ) : null}
    </div>
  );
}

// ---------------------------------------------------------------------------
// Tab Neraca Saldo
// ---------------------------------------------------------------------------

function NeracaSaldoTab() {
  const [searchParams, setSearchParams] = useSearchParams();
  const [asOf, setAsOf] = useState(
    () => searchParams.get("as_of") || todayWibIso(),
  );
  const [hideEmpty, setHideEmpty] = useState(true);

  const [result, setResult] = useState<TrialBalanceResult | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [errorCode, setErrorCode] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

  const debouncedAsOf = useDebouncedValue(asOf);

  const writeAsOf = (next: string) => {
    setSearchParams(
      (previous) => {
        const params = new URLSearchParams(previous);
        params.set("tab", "neraca-saldo");
        if (next) params.set("as_of", next);
        else params.delete("as_of");
        return params;
      },
      { replace: true },
    );
  };

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    setErrorCode(null);
    void trialBalance({ asOf: debouncedAsOf || null })
      .then((res) => {
        if (active) setResult(res);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        setResult(null);
        setError(errorMessage(cause, "Gagal memuat neraca saldo."));
        setErrorCode(
          cause instanceof LedgerServiceError ? (cause.code ?? null) : null,
        );
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [debouncedAsOf, reloadTick]);

  const visibleItems = result
    ? hideEmpty
      ? result.items.filter(
          (item) =>
            !(isZeroMoney(item.totalDebit) && isZeroMoney(item.totalCredit)),
        )
      : result.items
    : [];

  let difference = "0";
  if (result && !result.balanced) {
    try {
      const diff = BigInt(result.totalDebit) - BigInt(result.totalCredit);
      difference = (diff < 0n ? -diff : diff).toString();
    } catch {
      difference = "0";
    }
  }

  return (
    <div className="space-y-5">
      <Card className="space-y-4">
        <h2 className="text-lg font-semibold text-on-surface">Neraca Saldo</h2>
        <div className="grid gap-3 sm:grid-cols-2">
          <DateField
            label="Per tanggal"
            value={asOf}
            onChange={(iso) => {
              setAsOf(iso);
              writeAsOf(iso);
            }}
          />
          <div className="flex items-end">
            <LedgerSwitch
              label="Sembunyikan akun kosong"
              checked={hideEmpty}
              onChange={setHideEmpty}
            />
          </div>
        </div>
      </Card>

      {loading ? (
        <Card role="status" aria-label="Memuat neraca saldo">
          <Skeleton lines={5} />
        </Card>
      ) : error ? (
        <LedgerError
          message={error}
          code={errorCode}
          onRetry={() => setReloadTick((value) => value + 1)}
        />
      ) : result ? (
        <>
          <Card className="space-y-3">
            <div className="flex flex-wrap items-center justify-between gap-3">
              <div>
                <p className="text-sm font-semibold text-on-surface">
                  Status keseimbangan
                </p>
                <p className="text-xs text-on-surface-variant">
                  Per{" "}
                  {isoToDisplayDate(result.asOf) || result.asOf}
                </p>
              </div>
              <span
                role="status"
                className={`inline-flex min-h-12 items-center gap-2 rounded-full px-5 text-base font-bold ${
                  result.balanced
                    ? "bg-success-container text-on-success-container"
                    : "bg-error-container text-on-error-container"
                }`}
              >
                {result.balanced ? (
                  <CheckCircle2 aria-hidden="true" size={20} />
                ) : (
                  <AlertTriangle aria-hidden="true" size={20} />
                )}
                {result.balanced ? "Seimbang" : "TIDAK SEIMBANG"}
              </span>
            </div>
            {!result.balanced ? (
              <p
                role="alert"
                className="flex items-start gap-2 rounded-sm border border-error bg-error-container p-3 text-sm text-on-error-container"
              >
                <AlertTriangle
                  aria-hidden="true"
                  className="mt-0.5 shrink-0"
                  size={17}
                />
                <span>
                  Neraca saldo tidak seimbang. Selisih total debit dan kredit
                  sebesar {formatRupiah(difference)}. Periksa kembali jurnal
                  yang tercatat.
                </span>
              </p>
            ) : null}
          </Card>

          {visibleItems.length === 0 ? (
            <Card>
              <EmptyState
                title="Tidak ada akun untuk ditampilkan"
                description={
                  hideEmpty
                    ? "Semua akun bernilai nol per tanggal tersebut. Matikan sakelar untuk menampilkan akun kosong."
                    : "Belum ada akun pada neraca saldo."
                }
              />
            </Card>
          ) : (
            <>
              <div className="hidden rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
                <table className="w-full table-fixed border-collapse text-left text-sm">
                  <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                    <tr>
                      <th
                        scope="col"
                        className="w-[10%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                      >
                        Kode
                      </th>
                      <th
                        scope="col"
                        className="w-[27%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                      >
                        Nama
                      </th>
                      <th
                        scope="col"
                        className="w-[17%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                      >
                        Tipe
                      </th>
                      <th
                        scope="col"
                        className="w-[15%] border-b border-r border-outline-variant px-3 py-2.5 text-right font-medium"
                      >
                        Debit
                      </th>
                      <th
                        scope="col"
                        className="w-[15%] border-b border-r border-outline-variant px-3 py-2.5 text-right font-medium"
                      >
                        Kredit
                      </th>
                      <th
                        scope="col"
                        className="w-[16%] border-b border-outline-variant px-3 py-2.5 text-right font-medium"
                      >
                        Saldo
                      </th>
                    </tr>
                  </thead>
                  <tbody className="[&>tr:last-child>td]:border-b-0">
                    {visibleItems.map((item) => (
                      <tr
                        key={item.accountId}
                        className="align-top hover:bg-surface-container-low"
                      >
                        <td className="border-b border-r border-outline-variant px-3 py-2.5">
                          <Link
                            to={`/keuangan?tab=buku-besar&akun=${encodeURIComponent(item.accountCode)}`}
                            className="font-mono text-xs font-semibold text-primary hover:underline"
                          >
                            {item.accountCode}
                          </Link>
                        </td>
                        <td className="break-words border-b border-r border-outline-variant px-3 py-2.5 text-sm">
                          {item.accountName}
                        </td>
                        <td className="break-words border-b border-r border-outline-variant px-3 py-2.5 text-xs">
                          {accountTypeLabel(item.accountType)}
                        </td>
                        <td className="whitespace-nowrap border-b border-r border-outline-variant px-3 py-2.5 text-right text-xs tabular-nums">
                          {formatRupiah(item.totalDebit)}
                        </td>
                        <td className="whitespace-nowrap border-b border-r border-outline-variant px-3 py-2.5 text-right text-xs tabular-nums">
                          {formatRupiah(item.totalCredit)}
                        </td>
                        <td className="whitespace-nowrap border-b border-outline-variant px-3 py-2.5 text-right text-xs font-semibold tabular-nums">
                          {formatRupiah(item.balance)}
                        </td>
                      </tr>
                    ))}
                    <tr className="bg-surface-container-low font-semibold">
                      <td
                        colSpan={3}
                        className="border-b border-r border-outline-variant px-3 py-2.5 text-sm"
                      >
                        Total
                      </td>
                      <td className="whitespace-nowrap border-b border-r border-outline-variant px-3 py-2.5 text-right text-xs tabular-nums">
                        {formatRupiah(result.totalDebit)}
                      </td>
                      <td className="whitespace-nowrap border-b border-r border-outline-variant px-3 py-2.5 text-right text-xs tabular-nums">
                        {formatRupiah(result.totalCredit)}
                      </td>
                      <td className="border-b border-outline-variant px-3 py-2.5" />
                    </tr>
                  </tbody>
                </table>
              </div>

              <div className="space-y-3 lg:hidden">
                {visibleItems.map((item) => (
                  <Card key={item.accountId} className="space-y-3 p-4 text-sm">
                    <div className="flex flex-wrap items-start justify-between gap-2">
                      <Link
                        to={`/keuangan?tab=buku-besar&akun=${encodeURIComponent(item.accountCode)}`}
                        className="font-mono text-sm font-semibold text-primary hover:underline"
                      >
                        {item.accountCode}
                      </Link>
                      <StatusBadge kind="neutral">
                        {accountTypeLabel(item.accountType)}
                      </StatusBadge>
                    </div>
                    <p className="break-words font-medium text-on-surface">
                      {item.accountName}
                    </p>
                    <dl className="grid grid-cols-3 gap-3 border-t border-outline-variant pt-3">
                      <div className="min-w-0">
                        <dt className="text-xs text-on-surface-variant">
                          Debit
                        </dt>
                        <dd className="mt-1 break-words text-xs tabular-nums text-on-surface">
                          {formatRupiah(item.totalDebit)}
                        </dd>
                      </div>
                      <div className="min-w-0">
                        <dt className="text-xs text-on-surface-variant">
                          Kredit
                        </dt>
                        <dd className="mt-1 break-words text-xs tabular-nums text-on-surface">
                          {formatRupiah(item.totalCredit)}
                        </dd>
                      </div>
                      <div className="min-w-0">
                        <dt className="text-xs text-on-surface-variant">
                          Saldo
                        </dt>
                        <dd className="mt-1 break-words text-xs font-semibold tabular-nums text-on-surface">
                          {formatRupiah(item.balance)}
                        </dd>
                      </div>
                    </dl>
                  </Card>
                ))}
                <Card className="grid grid-cols-2 gap-3 p-4 text-sm">
                  <div className="min-w-0">
                    <p className="text-xs text-on-surface-variant">
                      Total debit
                    </p>
                    <p className="mt-1 break-words font-semibold tabular-nums text-on-surface">
                      {formatRupiah(result.totalDebit)}
                    </p>
                  </div>
                  <div className="min-w-0">
                    <p className="text-xs text-on-surface-variant">
                      Total kredit
                    </p>
                    <p className="mt-1 break-words font-semibold tabular-nums text-on-surface">
                      {formatRupiah(result.totalCredit)}
                    </p>
                  </div>
                </Card>
              </div>
            </>
          )}
        </>
      ) : null}
    </div>
  );
}

// ---------------------------------------------------------------------------
// Tab Daftar Akun
// ---------------------------------------------------------------------------

function AkunTab() {
  const [showInactive, setShowInactive] = useState(false);
  const [accounts, setAccounts] = useState<LedgerAccount[]>([]);
  const [total, setTotal] = useState(0);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [errorCode, setErrorCode] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

  const debouncedShowInactive = useDebouncedValue(showInactive);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    setErrorCode(null);
    void accountList({ includeInactive: debouncedShowInactive })
      .then((res) => {
        if (!active) return;
        setAccounts(res.items);
        setTotal(res.total);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        setAccounts([]);
        setTotal(0);
        setError(errorMessage(cause, "Gagal memuat daftar akun."));
        setErrorCode(
          cause instanceof LedgerServiceError ? (cause.code ?? null) : null,
        );
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [debouncedShowInactive, reloadTick]);

  return (
    <div className="space-y-5">
      <Card className="space-y-4">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div>
            <h2 className="text-lg font-semibold text-on-surface">
              Daftar Akun
            </h2>
            <p className="text-sm text-on-surface-variant" role="status">
              Total akun:{" "}
              <span className="font-semibold tabular-nums text-on-surface">
                {total}
              </span>
            </p>
          </div>
          <LedgerSwitch
            label="Tampilkan nonaktif"
            checked={showInactive}
            onChange={setShowInactive}
          />
        </div>
      </Card>

      {loading ? (
        <Card role="status" aria-label="Memuat daftar akun">
          <Skeleton lines={5} />
        </Card>
      ) : error ? (
        <LedgerError
          message={error}
          code={errorCode}
          onRetry={() => setReloadTick((value) => value + 1)}
        />
      ) : accounts.length === 0 ? (
        <Card>
          <EmptyState
            title="Belum ada akun"
            description={
              showInactive
                ? "Belum ada akun yang terdaftar."
                : "Tidak ada akun aktif. Aktifkan sakelar untuk melihat akun nonaktif."
            }
          />
        </Card>
      ) : (
        <>
          <div className="hidden rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
            <table className="w-full table-fixed border-collapse text-left text-sm">
              <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                <tr>
                  <th
                    scope="col"
                    className="w-[11%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                  >
                    Kode
                  </th>
                  <th
                    scope="col"
                    className="w-[35%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                  >
                    Nama
                  </th>
                  <th
                    scope="col"
                    className="w-[18%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                  >
                    Tipe
                  </th>
                  <th
                    scope="col"
                    className="w-[12%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                  >
                    Saldo normal
                  </th>
                  <th
                    scope="col"
                    className="w-[12%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                  >
                    Status
                  </th>
                  <th
                    scope="col"
                    className="w-[12%] border-b border-outline-variant px-3 py-2.5 font-medium"
                  >
                    Bawaan
                  </th>
                </tr>
              </thead>
              <tbody className="[&>tr:last-child>td]:border-b-0">
                {accounts.map((account) => (
                  <tr
                    key={account.accountId}
                    className="align-top hover:bg-surface-container-low"
                  >
                    <td className="border-b border-r border-outline-variant px-3 py-2.5">
                      <Link
                        to={`/keuangan?tab=buku-besar&akun=${encodeURIComponent(account.code)}`}
                        className="font-mono text-xs font-semibold text-primary hover:underline"
                      >
                        {account.code}
                      </Link>
                    </td>
                    <td className="break-words border-b border-r border-outline-variant px-3 py-2.5 text-sm">
                      {account.name}
                    </td>
                    <td className="break-words border-b border-r border-outline-variant px-3 py-2.5 text-xs">
                      {accountTypeLabel(account.accountType)}
                    </td>
                    <td className="border-b border-r border-outline-variant px-3 py-2.5 text-xs">
                      {normalBalanceLabel(account.normalBalance)}
                    </td>
                    <td className="border-b border-r border-outline-variant px-3 py-2.5">
                      <StatusBadge
                        kind={account.isActive ? "success" : "neutral"}
                      >
                        {account.isActive ? "Aktif" : "Nonaktif"}
                      </StatusBadge>
                    </td>
                    <td className="border-b border-outline-variant px-3 py-2.5">
                      <StatusBadge
                        kind={account.isSystem ? "neutral" : "warning"}
                      >
                        {account.isSystem ? "Bawaan" : "Kustom"}
                      </StatusBadge>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <div className="space-y-3 lg:hidden">
            {accounts.map((account) => (
              <Card key={account.accountId} className="space-y-3 p-4 text-sm">
                <div className="flex flex-wrap items-start justify-between gap-2">
                  <Link
                    to={`/keuangan?tab=buku-besar&akun=${encodeURIComponent(account.code)}`}
                    className="font-mono text-sm font-semibold text-primary hover:underline"
                  >
                    {account.code}
                  </Link>
                  <div className="flex flex-wrap gap-1">
                    <StatusBadge
                      kind={account.isActive ? "success" : "neutral"}
                    >
                      {account.isActive ? "Aktif" : "Nonaktif"}
                    </StatusBadge>
                    <StatusBadge
                      kind={account.isSystem ? "neutral" : "warning"}
                    >
                      {account.isSystem ? "Bawaan" : "Kustom"}
                    </StatusBadge>
                  </div>
                </div>
                <p className="break-words font-medium text-on-surface">
                  {account.name}
                </p>
                <dl className="grid grid-cols-2 gap-3 border-t border-outline-variant pt-3">
                  <div className="min-w-0">
                    <dt className="text-xs text-on-surface-variant">Tipe</dt>
                    <dd className="mt-1 break-words text-on-surface">
                      {accountTypeLabel(account.accountType)}
                    </dd>
                  </div>
                  <div className="min-w-0">
                    <dt className="text-xs text-on-surface-variant">
                      Saldo normal
                    </dt>
                    <dd className="mt-1 text-on-surface">
                      {normalBalanceLabel(account.normalBalance)}
                    </dd>
                  </div>
                </dl>
              </Card>
            ))}
          </div>
        </>
      )}
    </div>
  );
}
