import {
  useCallback,
  useEffect,
  useRef,
  useState,
  type FormEvent,
} from "react";
import { Link } from "react-router-dom";
import {
  Banknote,
  Calculator,
  Clock,
  History,
  Plus,
  Receipt,
  ShieldCheck,
} from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { ApprovalModal } from "../components/ApprovalModal";
import { useCashierSession } from "../components/CashierSessionContext";
import { useCashierSessionGuard } from "../components/useCashierSessionGuard";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { ErrorState } from "../components/ui/ErrorState";
import { SelectField, TextareaField, TextField } from "../components/ui/FormFields";
import { Modal } from "../components/ui/Modal";
import { PinPad } from "../components/ui/PinPad";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  ApprovalServiceError,
  pinStatus,
  type ApprovalGrant,
  type PinStatus,
} from "../services/approvalService";
import {
  CashServiceError,
  cashCountSubmit,
  cashExpenseRecord,
  cashFloatAdd,
  cashSessionClose,
  cashSessionCurrent,
  cashSessionGet,
  cashSessionList,
  cashSessionOpen,
  type CashMovement,
  type CashSessionDetail,
  type CashSessionListItem,
  type CashierSessionParams,
} from "../services/cashService";
import { usePayloadIdempotencyKey } from "../utils/idempotency";
import { formatDateTimeWIB, formatRupiah } from "../utils/formatters";
import { md5 } from "../utils/md5";
import { supabase } from "../lib/supabase";

const OPEN_REMINDER_KEY = "cash_session_open_reminder_wib";
const CLOSE_REMINDER_KEY = "cash_session_close_reminder_wib";
const DEFAULT_OPEN_REMINDER = "03:00";
const DEFAULT_CLOSE_REMINDER = "14:00";
const HISTORY_PAGE_SIZE = 10;

const CATEGORY_LABELS: Record<string, string> = {
  OPERASIONAL: "Operasional",
  BELANJA_KECIL: "Belanja Kecil",
  LAINNYA: "Lainnya",
};

const MOVEMENT_LABELS: Record<string, string> = {
  OPENING_FLOAT: "Modal Awal",
  FLOAT_ADDITION: "Tambah Modal",
  SALE_CASH: "Penjualan Tunai",
  RECEIVABLE_CASH: "Pembayaran Piutang Tunai",
  EXPENSE: "Pengeluaran Kas Laci",
};

const STATUS_LABELS: Record<string, string> = {
  OPEN: "Terbuka",
  COUNTED: "Sudah Dihitung",
  CLOSED: "Ditutup",
};

const DENOMINATIONS: Array<{ value: number; label: string }> = [
  { value: 100000, label: "Rp100.000" },
  { value: 50000, label: "Rp50.000" },
  { value: 20000, label: "Rp20.000" },
  { value: 10000, label: "Rp10.000" },
  { value: 5000, label: "Rp5.000" },
  { value: 2000, label: "Rp2.000" },
  { value: 1000, label: "Rp1.000" },
  { value: 500, label: "Koin Rp500" },
  { value: 200, label: "Koin Rp200" },
  { value: 100, label: "Koin Rp100" },
];

function formatReminder(raw: string | undefined, fallback: string): string {
  const value = (raw ?? fallback).trim();
  const match = /^(\d{1,2})[:.](\d{2})$/.exec(value);
  if (!match) return value.replace(":", ".");
  return `${match[1].padStart(2, "0")}.${match[2]}`;
}

function errorMessage(cause: unknown, fallback: string): string {
  if (cause instanceof CashServiceError || cause instanceof ApprovalServiceError) {
    return cause.message || fallback;
  }
  if (cause instanceof Error && cause.message) return cause.message;
  return fallback;
}

function errorCode(cause: unknown): string | undefined {
  if (cause instanceof CashServiceError || cause instanceof ApprovalServiceError) {
    return cause.code;
  }
  if (cause && typeof cause === "object") {
    const code = (cause as { code?: unknown }).code;
    if (typeof code === "string") return code;
  }
  return undefined;
}

function errorDetails(cause: unknown): Record<string, unknown> | undefined {
  if (cause instanceof CashServiceError || cause instanceof ApprovalServiceError) {
    return cause.details;
  }
  if (cause && typeof cause === "object") {
    const details = (cause as { details?: unknown }).details;
    if (details && typeof details === "object") {
      return details as Record<string, unknown>;
    }
  }
  return undefined;
}

function isApprovalRejection(cause: unknown): boolean {
  const code = errorCode(cause);
  return typeof code === "string" && code.startsWith("APR");
}

function movementSign(movement: CashMovement): string {
  return movement.direction === "OUT" ? "-" : "+";
}

export function KasPage() {
  const { user } = useAuth();
  const isCashier = user?.role === "CASHIER";
  const canManage = user?.role === "OWNER" || user?.role === "ADMIN";
  const { active: cashierSession } = useCashierSession();

  return (
    <div className="mx-auto max-w-5xl space-y-6">
      <div>
        <h1 className="text-2xl font-semibold text-on-surface">Kas</h1>
        <p className="mt-1 text-sm text-on-surface-variant">
          Buka, pantau, hitung fisik, dan tutup sesi kas toko.
        </p>
      </div>
      {isCashier && !cashierSession ? (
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
      ) : (
        <KasContent
          isCashier={isCashier}
          canManage={canManage}
          cashierSession={
            isCashier && cashierSession
              ? {
                  cashierSessionId: cashierSession.sessionId,
                  epoch: cashierSession.epoch,
                }
              : null
          }
        />
      )}
    </div>
  );
}

function useReminders() {
  const [openReminder, setOpenReminder] = useState<string | null>(null);
  const [closeReminder, setCloseReminder] = useState<string | null>(null);

  useEffect(() => {
    let active = true;
    void (async () => {
      try {
        const { data, error } = await supabase
          .from("system_settings")
          .select("key, value")
          .in("key", [OPEN_REMINDER_KEY, CLOSE_REMINDER_KEY]);
        if (error || !active) return;
        const rows = (data ?? []) as Array<{ key: string; value: unknown }>;
        const readValue = (key: string, fallback: string) => {
          const row = rows.find((item) => item.key === key);
          return typeof row?.value === "string" ? row.value : fallback;
        };
        setOpenReminder(formatReminder(readValue(OPEN_REMINDER_KEY, DEFAULT_OPEN_REMINDER), DEFAULT_OPEN_REMINDER));
        setCloseReminder(formatReminder(readValue(CLOSE_REMINDER_KEY, DEFAULT_CLOSE_REMINDER), DEFAULT_CLOSE_REMINDER));
      } catch {
        // Gagal baca pengingat -> sembunyikan saja.
      }
    })();
    return () => {
      active = false;
    };
  }, []);

  return { openReminder, closeReminder };
}

function KasContent({
  isCashier,
  canManage,
  cashierSession,
}: {
  isCashier: boolean;
  canManage: boolean;
  cashierSession: CashierSessionParams | null;
}) {
  const { openReminder, closeReminder } = useReminders();
  const handleSessionError = useCashierSessionGuard();
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);
  const [detail, setDetail] = useState<CashSessionDetail | null>(null);
  const [pin, setPin] = useState<PinStatus | null>(null);
  const [serviceNotice, setServiceNotice] = useState<string | null>(null);
  const [closeResult, setCloseResult] = useState<{
    closedAt: string;
    expectedAmount: string;
    countedAmount: string;
    difference: string;
    differenceReason: string | null;
  } | null>(null);

  const reload = useCallback(() => setReloadTick((value) => value + 1), []);
  const reloadWithNotice = useCallback(
    (message: string) => {
      setServiceNotice(message);
      setReloadTick((value) => value + 1);
    },
    [],
  );

  useEffect(() => {
    let active = true;
    setLoading(true);
    setLoadError(null);
    void (async () => {
      try {
        const [current, status] = await Promise.all([
          cashSessionCurrent(),
          pinStatus(),
        ]);
        if (!active) return;
        setPin(status);
        if (current) {
          const session = await cashSessionGet(current.cashSessionId);
          if (active) setDetail(session);
        } else {
          if (active) setDetail(null);
        }
      } catch (cause) {
        if (handleSessionError(cause)) return;
        if (active) setLoadError(errorMessage(cause, "Gagal memuat sesi kas."));
      } finally {
        if (active) setLoading(false);
      }
    })();
    return () => {
      active = false;
    };
  }, [reloadTick, handleSessionError]);

  if (loading) {
    return (
      <div className="space-y-3">
        <Skeleton className="h-28 w-full" />
        <Skeleton className="h-48 w-full" />
      </div>
    );
  }
  if (loadError) {
    return <ErrorState description={loadError} onRetry={reload} />;
  }

  return (
    <div className="space-y-6">
      {serviceNotice ? (
        <div
          role="alert"
          className="flex flex-wrap items-center justify-between gap-2 rounded-sm border border-warning/40 bg-warning-container p-3 text-sm text-on-warning-container"
        >
          <span>{serviceNotice}</span>
          <Button variant="outlined" onClick={() => setServiceNotice(null)}>
            Tutup
          </Button>
        </div>
      ) : null}
      {closeResult ? (
        <Card className="border-success/40">
          <div className="space-y-2">
            <StatusBadge kind="success">Sesi kas ditutup</StatusBadge>
            <p className="text-sm font-medium text-on-surface">
              Sesi kas berhasil ditutup ({formatDateTimeWIB(closeResult.closedAt)}).
            </p>
            <dl className="grid gap-2 text-sm sm:grid-cols-2">
              <div>
                <dt className="text-on-surface-variant">Saldo sistem</dt>
                <dd className="font-semibold tabular-nums">
                  {formatRupiah(closeResult.expectedAmount)}
                </dd>
              </div>
              <div>
                <dt className="text-on-surface-variant">Hitungan fisik</dt>
                <dd className="font-semibold tabular-nums">
                  {formatRupiah(closeResult.countedAmount)}
                </dd>
              </div>
              <div>
                <dt className="text-on-surface-variant">Selisih</dt>
                <dd
                  className={`font-semibold tabular-nums ${
                    closeResult.difference !== "0" ? "text-error" : ""
                  }`}
                >
                  {formatRupiah(closeResult.difference)}
                </dd>
              </div>
              {closeResult.difference !== "0" ? (
                <div>
                  <dt className="text-on-surface-variant">Alasan selisih</dt>
                  <dd className="font-medium">
                    {closeResult.differenceReason ?? "—"}
                  </dd>
                </div>
              ) : null}
            </dl>
          </div>
        </Card>
      ) : null}

      {detail === null ? (
        <BukaKasPanel
          pin={pin}
          cashierSession={cashierSession}
          openReminder={openReminder}
          onOpened={(sessionId) => {
            setCloseResult(null);
            void (async () => {
              try {
                const session = await cashSessionGet(sessionId);
                setDetail(session);
              } catch (cause) {
                if (handleSessionError(cause)) return;
                reload();
              }
            })();
          }}
          onRefresh={reload}
        />
      ) : detail.status === "OPEN" ? (
        <SesiOpenPanel
          detail={detail}
          isCashier={isCashier}
          cashierSession={cashierSession}
          closeReminder={closeReminder}
          onChanged={reload}
          onReloadWithNotice={reloadWithNotice}
        />
      ) : (
        <SesiCountedPanel
          detail={detail}
          cashierSession={cashierSession}
          closeReminder={closeReminder}
          onChanged={reload}
          onReloadWithNotice={reloadWithNotice}
          onClosed={(result) => {
            setCloseResult({
              closedAt: result.closedAt,
              expectedAmount: result.expectedAmount,
              countedAmount: result.countedAmount,
              difference: result.difference,
              differenceReason: result.differenceReason,
            });
            reload();
          }}
        />
      )}

      {canManage ? <RiwayatSesi refreshTick={reloadTick} /> : null}
    </div>
  );
}

// ---------------------------------------------------------------------------
// Buka Kas
// ---------------------------------------------------------------------------

function BukaKasPanel({
  pin,
  cashierSession,
  openReminder,
  onOpened,
  onRefresh,
}: {
  pin: PinStatus | null;
  cashierSession: CashierSessionParams | null;
  openReminder: string | null;
  onOpened: (sessionId: string) => void;
  onRefresh: () => void;
}) {
  const [openingFloat, setOpeningFloat] = useState("0");
  const [pinValue, setPinValue] = useState("");
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [pinNotSet, setPinNotSet] = useState(false);
  const [lockSeconds, setLockSeconds] = useState(0);
  const handleSessionError = useCashierSessionGuard();
  const idempotencyKey = usePayloadIdempotencyKey();

  useEffect(() => {
    if (pin?.hasPin === false) setPinNotSet(true);
    if (pin?.locked) setLockSeconds(pin.lockedSecondsRemaining);
  }, [pin]);

  useEffect(() => {
    if (lockSeconds <= 0) return;
    const timer = window.setInterval(() => {
      setLockSeconds((value) => (value <= 1 ? 0 : value - 1));
    }, 1000);
    return () => window.clearInterval(timer);
  }, [lockSeconds > 0]);

  const locked = lockSeconds > 0;

  const handleSubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (submitting || locked) return;
    setError(null);
    const floatText = openingFloat.trim() === "" ? "0" : openingFloat.trim();
    const floatNumber = /^\d+$/.test(floatText) ? Number(floatText) : NaN;
    if (!Number.isSafeInteger(floatNumber) || floatNumber < 0 || floatNumber > 100000000) {
      setError("Modal awal harus antara 0 dan 100000000.");
      return;
    }
    if (!/^\d{6}$/.test(pinValue)) {
      setError("PIN harus tepat 6 digit angka.");
      return;
    }
    const enteredPin = pinValue;
    setPinValue("");
    setSubmitting(true);
    try {
      const result = await cashSessionOpen({
        pin: enteredPin,
        openingFloat: floatText,
        idempotencyKey: idempotencyKey.get({
          pin: enteredPin,
          openingFloat: floatText,
          cashierSession: cashierSession ?? null,
        }),
        cashierSession,
      });
      idempotencyKey.reset();
      onOpened(result.cashSessionId);
    } catch (cause) {
      const code = errorCode(cause);
      const details = errorDetails(cause);
      if (handleSessionError(cause)) return;
      if (code === "CSH01") {
        setError("Sesi kas masih terbuka.");
        onRefresh();
      } else if (details?.pin_not_set === true) {
        setPinNotSet(true);
        setError(errorMessage(cause, "Buat PIN terlebih dahulu."));
      } else {
        const remaining = details?.locked_seconds_remaining;
        if (typeof remaining === "number" && remaining > 0) {
          setLockSeconds(Math.ceil(remaining));
          setError(`PIN terkunci. Coba lagi dalam ${Math.ceil(remaining)} detik.`);
        } else {
          setError(errorMessage(cause, "Gagal membuka sesi kas."));
        }
      }
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <Card>
      <form onSubmit={(event) => void handleSubmit(event)} className="space-y-4">
        <div className="flex items-start gap-3">
          <span className="inline-flex size-10 shrink-0 items-center justify-center rounded-full bg-primary-container text-on-primary-container">
            <Banknote aria-hidden="true" size={20} />
          </span>
          <div>
            <h2 className="text-lg font-semibold text-on-surface">Buka Kas</h2>
            <p className="text-sm text-on-surface-variant">
              Mulai sesi kas baru dengan menghitung modal kembalian awal.
            </p>
          </div>
        </div>

        {openReminder ? (
          <p className="flex items-center gap-2 text-sm text-on-surface-variant">
            <Clock aria-hidden="true" size={16} />
            Pengingat buka kas: {openReminder} WIB
          </p>
        ) : null}

        {pinNotSet ? (
          <div
            role="alert"
            className="space-y-2 rounded-sm border border-warning/40 bg-warning-container p-3 text-sm text-on-warning-container"
          >
            <p>{error ?? "Buat PIN terlebih dahulu."}</p>
            <Link to="/akun/pin" className="inline-flex min-h-11 items-center underline font-semibold">
              Atur PIN di sini
            </Link>
          </div>
        ) : null}

        <TextField
          label="Modal Kas Kembalian (Opsional)"
          inputMode="numeric"
          autoComplete="off"
          value={openingFloat}
          onChange={(event) =>
            setOpeningFloat(event.currentTarget.value.replace(/\D/g, ""))
          }
          helperText="Bukan omzet atau pendapatan. Isi 0 bila tidak ada modal kembalian."
          disabled={submitting || locked || pinNotSet}
        />

        <div className="flex flex-col gap-2">
          <p className="text-sm font-semibold text-on-surface">Konfirmasi PIN Kasir</p>
          <p className="text-sm text-on-surface-variant">
            Masukkan 6 digit PIN Anda untuk membuka sesi kas.
          </p>
          <PinPad
            value={pinValue}
            onChange={setPinValue}
            disabled={submitting || locked || pinNotSet}
            label="PIN buka kas"
          />
        </div>

        {locked ? (
          <p role="alert" className="text-sm text-error">
            PIN terkunci. Coba lagi dalam {lockSeconds} detik.
          </p>
        ) : error && !pinNotSet ? (
          <p
            role="alert"
            className="rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
          >
            {error}
          </p>
        ) : null}

        <Button
          type="submit"
          className="w-full"
          disabled={submitting || locked || pinNotSet || pinValue.length !== 6}
        >
          {submitting ? "Membuka..." : "Buka Kas"}
        </Button>
      </form>
    </Card>
  );
}

// ---------------------------------------------------------------------------
// Ringkasan pergerakan
// ---------------------------------------------------------------------------

function MovementList({ movements }: { movements: CashMovement[] }) {
  if (movements.length === 0) {
    return (
      <p className="text-sm text-on-surface-variant">
        Belum ada pergerakan kas pada sesi ini.
      </p>
    );
  }
  return (
    <ul className="divide-y divide-outline-variant" aria-label="Pergerakan kas">
      {movements.map((movement) => (
        <li key={movement.movementId} className="flex flex-wrap items-start justify-between gap-2 py-3">
          <div className="min-w-0">
            <p className="font-medium text-on-surface">
              {MOVEMENT_LABELS[movement.kind] ?? movement.kind}
            </p>
            <p className="text-sm text-on-surface-variant">
              {formatDateTimeWIB(movement.createdAt)} · {movement.createdByName}
            </p>
            {movement.category ? (
              <p className="text-sm text-on-surface-variant">
                Kategori: {CATEGORY_LABELS[movement.category] ?? movement.category}
              </p>
            ) : null}
            {movement.note ? (
              <p className="text-sm text-on-surface">{movement.note}</p>
            ) : null}
          </div>
          <p
            className={`font-semibold tabular-nums ${
              movement.direction === "OUT" ? "text-error" : "text-on-surface"
            }`}
          >
            {movementSign(movement)}
            {formatRupiah(movement.amount)}
          </p>
        </li>
      ))}
    </ul>
  );
}

// ---------------------------------------------------------------------------
// Sesi OPEN (blind count)
// ---------------------------------------------------------------------------

interface CachedApproval {
  grant: ApprovalGrant;
  signature: string;
}

function approvalStillValid(cached: CachedApproval | null, signature: string): boolean {
  if (!cached) return false;
  if (cached.signature !== signature) return false;
  const expires = Date.parse(cached.grant.expiresAt);
  return Number.isNaN(expires) ? true : expires > Date.now();
}

function SesiOpenPanel({
  detail,
  isCashier,
  cashierSession,
  closeReminder,
  onChanged,
  onReloadWithNotice,
}: {
  detail: CashSessionDetail;
  isCashier: boolean;
  cashierSession: CashierSessionParams | null;
  closeReminder: string | null;
  onChanged: () => void;
  onReloadWithNotice: (message: string) => void;
}) {
  const [expenseOpen, setExpenseOpen] = useState(false);
  const [expenseAmount, setExpenseAmount] = useState("");
  const [expenseCategory, setExpenseCategory] = useState<
    "OPERASIONAL" | "BELANJA_KECIL" | "LAINNYA"
  >("OPERASIONAL");
  const [expenseNote, setExpenseNote] = useState("");
  const [expenseError, setExpenseError] = useState<string | null>(null);
  const [expenseSubmitting, setExpenseSubmitting] = useState(false);
  const [expenseApprovalOpen, setExpenseApprovalOpen] = useState(false);
  const handleSessionError = useCashierSessionGuard();
  const expenseIdempotency = usePayloadIdempotencyKey();
  const floatIdempotency = usePayloadIdempotencyKey();
  const expenseApprovalRef = useRef<CachedApproval | null>(null);

  const [floatOpen, setFloatOpen] = useState(false);
  const [floatAmount, setFloatAmount] = useState("");
  const [floatError, setFloatError] = useState<string | null>(null);
  const [floatSubmitting, setFloatSubmitting] = useState(false);
  const [floatApprovalOpen, setFloatApprovalOpen] = useState(false);
  const floatApprovalRef = useRef<CachedApproval | null>(null);

  const [counting, setCounting] = useState(false);

  const openExpense = () => {
    setExpenseAmount("");
    setExpenseCategory("OPERASIONAL");
    setExpenseNote("");
    setExpenseError(null);
    expenseApprovalRef.current = null;
    setExpenseOpen(true);
  };

  const openFloat = () => {
    setFloatAmount("");
    setFloatError(null);
    floatApprovalRef.current = null;
    setFloatOpen(true);
  };

  const expenseSubject = useCallback(
    (category: string, note: string) => ({
      op: "CASH_EXPENSE",
      cash_session_id: detail.cashSessionId,
      category,
      note_hash: md5(note.trim()),
    }),
    [detail.cashSessionId],
  );

  const floatSubject = useCallback(
    () => ({ op: "FLOAT_ADDITION", cash_session_id: detail.cashSessionId }),
    [detail.cashSessionId],
  );

  const executeExpense = async (approvalId: string | null) => {
    setExpenseSubmitting(true);
    setExpenseError(null);
    try {
      const amount = expenseAmount.trim();
      const result = await cashExpenseRecord({
        cashSessionId: detail.cashSessionId,
        amount,
        category: expenseCategory,
        note: expenseNote.trim(),
        approvalId,
        idempotencyKey: expenseIdempotency.get({
          cashSessionId: detail.cashSessionId,
          amount,
          category: expenseCategory,
          note: expenseNote.trim(),
          approvalId,
          cashierSession: cashierSession ?? null,
        }),
        cashierSession,
      });
      expenseIdempotency.reset();
      expenseApprovalRef.current = null;
      setExpenseOpen(false);
      if (result) onChanged();
    } catch (cause) {
      if (handleSessionError(cause)) return;
      if (isCashier && isApprovalRejection(cause)) {
        expenseApprovalRef.current = null;
        setExpenseError(errorMessage(cause, "Persetujuan gagal."));
        setExpenseApprovalOpen(true);
      } else {
        setExpenseError(errorMessage(cause, "Gagal mencatat pengeluaran kas."));
        if (isCashier && expenseApprovalRef.current) {
          // Approval dipakai ulang selama belum kedaluwarsa.
        }
      }
    } finally {
      setExpenseSubmitting(false);
    }
  };

  const handleExpenseSubmit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setExpenseError(null);
    const amountText = expenseAmount.trim();
    const amountNumber = /^\d+$/.test(amountText) ? Number(amountText) : NaN;
    if (!Number.isSafeInteger(amountNumber) || amountNumber <= 0) {
      setExpenseError("Jumlah pengeluaran harus bilangan bulat Rupiah lebih dari 0.");
      return;
    }
    if (expenseNote.trim().length < 3) {
      setExpenseError("Catatan pengeluaran wajib minimal 3 karakter.");
      return;
    }
    if (isCashier) {
      const signature = JSON.stringify({
        subject: expenseSubject(expenseCategory, expenseNote),
        amount: amountText,
      });
      const cached = expenseApprovalRef.current;
      if (approvalStillValid(cached, signature)) {
        void executeExpense(cached!.grant.approvalId);
      } else {
        expenseApprovalRef.current = null;
        setExpenseApprovalOpen(true);
      }
    } else {
      void executeExpense(null);
    }
  };

  const onExpenseApproved = (grant: ApprovalGrant) => {
    const signature = JSON.stringify({
      subject: expenseSubject(expenseCategory, expenseNote),
      amount: expenseAmount.trim(),
    });
    expenseApprovalRef.current = { grant, signature };
    setExpenseApprovalOpen(false);
    void executeExpense(grant.approvalId);
  };

  const executeFloat = async (approvalId: string) => {
    setFloatSubmitting(true);
    setFloatError(null);
    try {
      await cashFloatAdd({
        cashSessionId: detail.cashSessionId,
        amount: floatAmount.trim(),
        approvalId,
        idempotencyKey: floatIdempotency.get({
          cashSessionId: detail.cashSessionId,
          amount: floatAmount.trim(),
          approvalId,
          cashierSession: cashierSession ?? null,
        }),
        cashierSession,
      });
      floatIdempotency.reset();
      floatApprovalRef.current = null;
      setFloatOpen(false);
      onChanged();
    } catch (cause) {
      if (handleSessionError(cause)) return;
      if (isApprovalRejection(cause)) {
        floatApprovalRef.current = null;
        setFloatError(errorMessage(cause, "Persetujuan gagal."));
        setFloatApprovalOpen(true);
      } else {
        setFloatError(errorMessage(cause, "Gagal menambah modal kas."));
      }
    } finally {
      setFloatSubmitting(false);
    }
  };

  const handleFloatSubmit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setFloatError(null);
    const amountText = floatAmount.trim();
    const amountNumber = /^\d+$/.test(amountText) ? Number(amountText) : NaN;
    if (!Number.isSafeInteger(amountNumber) || amountNumber <= 0) {
      setFloatError("Jumlah tambah modal harus bilangan bulat Rupiah lebih dari 0.");
      return;
    }
    const signature = JSON.stringify({
      subject: floatSubject(),
      amount: amountText,
    });
    const cached = floatApprovalRef.current;
    if (approvalStillValid(cached, signature)) {
      void executeFloat(cached!.grant.approvalId);
    } else {
      floatApprovalRef.current = null;
      setFloatApprovalOpen(true);
    }
  };

  const onFloatApproved = (grant: ApprovalGrant) => {
    const signature = JSON.stringify({
      subject: floatSubject(),
      amount: floatAmount.trim(),
    });
    floatApprovalRef.current = { grant, signature };
    setFloatApprovalOpen(false);
    void executeFloat(grant.approvalId);
  };

  if (counting) {
    return (
      <HitungKasPanel
        detail={detail}
        cashierSession={cashierSession}
        onCancel={() => setCounting(false)}
        onReloadWithNotice={onReloadWithNotice}
        onSubmitted={() => {
          setCounting(false);
          onChanged();
        }}
      />
    );
  }

  return (
    <div className="space-y-5">
      <Card>
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div>
            <div className="flex flex-wrap items-center gap-2">
              <StatusBadge kind="success">Sesi Terbuka</StatusBadge>
              <span className="text-sm text-on-surface-variant">
                Blind count — lakukan hitungan fisik tanpa melihat ringkasan sistem.
              </span>
            </div>
            <h2 className="mt-3 text-lg font-semibold text-on-surface">
              Ringkasan Sesi Kas
            </h2>
            <p className="mt-1 text-sm text-on-surface-variant">
              Dibuka {formatDateTimeWIB(detail.openedAt)} oleh {detail.openedByName}
            </p>
            {closeReminder ? (
              <p className="mt-1 flex items-center gap-2 text-sm text-on-surface-variant">
                <Clock aria-hidden="true" size={16} />
                Pengingat tutup kas: {closeReminder} WIB
              </p>
            ) : null}
          </div>
          <div className="flex flex-wrap gap-2">
            <Button
              variant="outlined"
              icon={<Receipt aria-hidden="true" size={17} />}
              onClick={openExpense}
            >
              Pengeluaran Laci
            </Button>
            <Button
              variant="outlined"
              icon={<Plus aria-hidden="true" size={17} />}
              onClick={openFloat}
            >
              Tambah Modal
            </Button>
            <Button
              icon={<Calculator aria-hidden="true" size={17} />}
              onClick={() => setCounting(true)}
            >
              Hitung &amp; Tutup Kas
            </Button>
          </div>
        </div>
      </Card>

      <Card>
        <h3 className="mb-2 text-base font-semibold text-on-surface">
          Pergerakan Kas Sesi Ini
        </h3>
        <MovementList movements={detail.movements} />
      </Card>

      {/* Modal Pengeluaran Laci */}
      <Modal
        open={expenseOpen}
        onClose={() => {
          if (!expenseSubmitting) setExpenseOpen(false);
        }}
        title="Pengeluaran Laci"
        description="Catat uang tunai yang keluar dari laci kas."
      >
        <form onSubmit={handleExpenseSubmit} className="space-y-4">
          <TextField
            label="Jumlah (Rp)"
            inputMode="numeric"
            autoComplete="off"
            value={expenseAmount}
            onChange={(event) =>
              setExpenseAmount(event.currentTarget.value.replace(/\D/g, ""))
            }
            disabled={expenseSubmitting}
          />
          <SelectField
            label="Kategori"
            value={expenseCategory}
            onChange={(event) =>
              setExpenseCategory(
                event.currentTarget.value as
                  | "OPERASIONAL"
                  | "BELANJA_KECIL"
                  | "LAINNYA",
              )
            }
            disabled={expenseSubmitting}
          >
            <option value="OPERASIONAL">Operasional</option>
            <option value="BELANJA_KECIL">Belanja Kecil</option>
            <option value="LAINNYA">Lainnya</option>
          </SelectField>
          <TextareaField
            label="Catatan"
            value={expenseNote}
            onChange={(event) => setExpenseNote(event.currentTarget.value)}
            helperText="Wajib diisi minimal 3 karakter."
            disabled={expenseSubmitting}
          />
          {expenseError ? (
            <p role="alert" className="text-sm text-error">
              {expenseError}
            </p>
          ) : null}
          <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
            <Button
              variant="outlined"
              onClick={() => setExpenseOpen(false)}
              disabled={expenseSubmitting}
            >
              Batal
            </Button>
            <Button
              type="submit"
              disabled={expenseSubmitting}
              icon={isCashier ? <ShieldCheck aria-hidden="true" size={17} /> : undefined}
            >
              {expenseSubmitting
                ? "Menyimpan..."
                : isCashier
                  ? "Minta Persetujuan & Catat"
                  : "Catat Pengeluaran"}
            </Button>
          </div>
        </form>
      </Modal>

      <ApprovalModal
        open={expenseApprovalOpen}
        action="CASH_EXPENSE"
        subject={expenseSubject(expenseCategory, expenseNote)}
        amount={expenseAmount.trim() || "0"}
        title="Persetujuan Pengeluaran Laci"
        description="Minta Pemilik atau Admin memasukkan PIN untuk menyetujui pengeluaran kas ini."
        summary={`Pengeluaran ${formatRupiah(expenseAmount.trim() || "0")} — ${
          CATEGORY_LABELS[expenseCategory]
        }`}
        onApproved={onExpenseApproved}
        onCancel={() => setExpenseApprovalOpen(false)}
      />

      {/* Modal Tambah Modal */}
      <Modal
        open={floatOpen}
        onClose={() => {
          if (!floatSubmitting) setFloatOpen(false);
        }}
        title="Tambah Modal"
        description="Tambahkan uang tunai ke laci kas. Selalu memerlukan persetujuan Pemilik/Admin."
      >
        <form onSubmit={handleFloatSubmit} className="space-y-4">
          <TextField
            label="Jumlah (Rp)"
            inputMode="numeric"
            autoComplete="off"
            value={floatAmount}
            onChange={(event) =>
              setFloatAmount(event.currentTarget.value.replace(/\D/g, ""))
            }
            disabled={floatSubmitting}
          />
          {floatError ? (
            <p role="alert" className="text-sm text-error">
              {floatError}
            </p>
          ) : null}
          <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
            <Button
              variant="outlined"
              onClick={() => setFloatOpen(false)}
              disabled={floatSubmitting}
            >
              Batal
            </Button>
            <Button
              type="submit"
              disabled={floatSubmitting}
              icon={<ShieldCheck aria-hidden="true" size={17} />}
            >
              {floatSubmitting ? "Menyimpan..." : "Minta Persetujuan"}
            </Button>
          </div>
        </form>
      </Modal>

      <ApprovalModal
        open={floatApprovalOpen}
        action="CASH_SESSION"
        subject={floatSubject()}
        amount={floatAmount.trim() || "0"}
        title="Persetujuan Tambah Modal"
        description="Minta Pemilik atau Admin memasukkan PIN untuk menyetujui penambahan modal kas."
        summary={`Tambah modal ${formatRupiah(floatAmount.trim() || "0")}`}
        onApproved={onFloatApproved}
        onCancel={() => setFloatApprovalOpen(false)}
      />
    </div>
  );
}

// ---------------------------------------------------------------------------
// Hitung fisik (blind count langkah 1)
// ---------------------------------------------------------------------------

function HitungKasPanel({
  detail,
  cashierSession,
  onCancel,
  onSubmitted,
  onReloadWithNotice,
}: {
  detail: CashSessionDetail;
  cashierSession: CashierSessionParams | null;
  onCancel: () => void;
  onSubmitted: () => void;
  onReloadWithNotice: (message: string) => void;
}) {
  const [counted, setCounted] = useState("");
  const [counts, setCounts] = useState<Record<string, string>>({});
  const [error, setError] = useState<string | null>(null);
  const [submitting, setSubmitting] = useState(false);
  const [confirmOpen, setConfirmOpen] = useState(false);
  const handleSessionError = useCashierSessionGuard();
  const idempotencyKey = usePayloadIdempotencyKey();

  const denominationTotal = DENOMINATIONS.reduce((sum, item) => {
    const raw = counts[String(item.value)] ?? "";
    const quantity = /^\d+$/.test(raw) ? Number(raw) : 0;
    return sum + item.value * quantity;
  }, 0);
  const hasDenominations = DENOMINATIONS.some(
    (item) => (counts[String(item.value)] ?? "").trim() !== "",
  );

  const validate = (): { amount: string; denominations: Record<string, string> | null } | null => {
    const amountText = counted.trim();
    const amountNumber = /^\d+$/.test(amountText) ? Number(amountText) : NaN;
    if (!Number.isSafeInteger(amountNumber) || amountNumber < 0) {
      setError("Jumlah hitungan fisik harus bilangan bulat Rupiah minimal 0.");
      return null;
    }
    for (const item of DENOMINATIONS) {
      const raw = (counts[String(item.value)] ?? "").trim();
      if (raw !== "" && !/^\d+$/.test(raw)) {
        setError("Jumlah lembar/koin harus bilangan bulat minimal 0.");
        return null;
      }
    }
    let denominations: Record<string, string> | null = null;
    if (hasDenominations) {
      if (denominationTotal !== amountNumber) {
        setError("Total rincian denominasi tidak sama dengan jumlah hitungan.");
        return null;
      }
      denominations = {};
      for (const item of DENOMINATIONS) {
        const raw = (counts[String(item.value)] ?? "").trim();
        if (/^\d+$/.test(raw) && Number(raw) > 0) {
          denominations[String(item.value)] = raw.replace(/^0+(?=\d)/, "");
        }
      }
      if (Object.keys(denominations).length === 0) denominations = null;
    }
    return { amount: amountText, denominations };
  };

  const handlePrepare = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setError(null);
    const validated = validate();
    if (!validated) return;
    setConfirmOpen(true);
  };

  const handleConfirm = async () => {
    const validated = validate();
    if (!validated) {
      setConfirmOpen(false);
      return;
    }
    setSubmitting(true);
    setError(null);
    try {
      await cashCountSubmit({
        cashSessionId: detail.cashSessionId,
        countedAmount: validated.amount,
        denominations: validated.denominations,
        idempotencyKey: idempotencyKey.get({
          cashSessionId: detail.cashSessionId,
          countedAmount: validated.amount,
          denominations: validated.denominations,
          cashierSession: cashierSession ?? null,
        }),
        cashierSession,
      });
      idempotencyKey.reset();
      setConfirmOpen(false);
      onSubmitted();
    } catch (cause) {
      setConfirmOpen(false);
      if (handleSessionError(cause)) return;
      if (errorCode(cause) === "CSH04") {
        onReloadWithNotice(errorMessage(cause, "Hitungan sudah terkunci."));
      } else {
        setError(errorMessage(cause, "Gagal mengirim hitungan fisik."));
      }
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <Card>
      <form onSubmit={handlePrepare} className="space-y-4">
        <div>
          <h2 className="text-lg font-semibold text-on-surface">
            Hitung &amp; Tutup Kas
          </h2>
          <p className="mt-1 text-sm text-on-surface-variant">
            Hitung uang fisik di laci tanpa melihat saldo sistem. Setelah
            dikunci, hitungan tidak bisa diubah.
          </p>
        </div>

        <TextField
          label="Jumlah uang fisik (Rp)"
          inputMode="numeric"
          autoComplete="off"
          value={counted}
          onChange={(event) =>
            setCounted(event.currentTarget.value.replace(/\D/g, ""))
          }
          disabled={submitting}
        />

        <fieldset className="space-y-2">
          <legend className="text-sm font-semibold text-on-surface">
            Rincian pecahan (opsional)
          </legend>
          <p className="text-sm text-on-surface-variant">
            Isi jumlah lembar/koin per pecahan. Bila diisi, totalnya harus sama
            dengan jumlah uang fisik.
          </p>
          <div className="grid gap-2 sm:grid-cols-2">
            {DENOMINATIONS.map((item) => (
              <TextField
                key={item.value}
                label={`${item.label} (lembar/koin)`}
                inputMode="numeric"
                autoComplete="off"
                value={counts[String(item.value)] ?? ""}
                onChange={(event) => {
                  const digits = event.currentTarget.value.replace(/\D/g, "");
                  setCounts((current) => ({
                    ...current,
                    [String(item.value)]: digits,
                  }));
                }}
                disabled={submitting}
              />
            ))}
          </div>
          {hasDenominations ? (
            <p className="text-sm text-on-surface-variant">
              Jumlah rincian pecahan: {formatRupiah(denominationTotal)}
            </p>
          ) : null}
        </fieldset>

        {error ? (
          <p
            role="alert"
            className="rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
          >
            {error}
          </p>
        ) : null}

        <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
          <Button variant="outlined" onClick={onCancel} disabled={submitting}>
            Kembali
          </Button>
          <Button type="submit" disabled={submitting}>
            Kunci &amp; Kirim Hitungan
          </Button>
        </div>
      </form>

      <Modal
        open={confirmOpen}
        onClose={() => {
          if (!submitting) setConfirmOpen(false);
        }}
        title="Kirim Hitungan Fisik?"
        description="Hitungan tidak bisa diubah setelah dikunci dan dikirim."
        variant="warning"
      >
        <div className="space-y-4">
          <p className="text-sm text-on-surface">
            Jumlah uang fisik yang akan dikunci:{" "}
            <strong className="tabular-nums">
              {formatRupiah(counted.trim() || "0")}
            </strong>
          </p>
          <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
            <Button
              variant="outlined"
              onClick={() => setConfirmOpen(false)}
              disabled={submitting}
            >
              Batal
            </Button>
            <Button
              onClick={() => void handleConfirm()}
              disabled={submitting}
            >
              {submitting ? "Mengirim..." : "Kunci & Kirim Hitungan"}
            </Button>
          </div>
        </div>
      </Modal>
    </Card>
  );
}

// ---------------------------------------------------------------------------
// Sesi COUNTED (read-only + tutup kas dengan PIN)
// ---------------------------------------------------------------------------

function SesiCountedPanel({
  detail,
  cashierSession,
  closeReminder,
  onChanged,
  onReloadWithNotice,
  onClosed,
}: {
  detail: CashSessionDetail;
  cashierSession: CashierSessionParams | null;
  closeReminder: string | null;
  onChanged: () => void;
  onReloadWithNotice: (message: string) => void;
  onClosed: (result: {
    closedAt: string;
    expectedAmount: string;
    countedAmount: string;
    difference: string;
    differenceReason: string | null;
  }) => void;
}) {
  const [reason, setReason] = useState("");
  const [pinValue, setPinValue] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [submitting, setSubmitting] = useState(false);
  const [lockSeconds, setLockSeconds] = useState(0);
  const handleSessionError = useCashierSessionGuard();
  const idempotencyKey = usePayloadIdempotencyKey();

  const expected = detail.expectedAmount ?? "0";
  const counted = detail.countedAmount ?? "0";
  const difference = detail.difference ?? "0";
  const needsReason = difference !== "0";
  const locked = lockSeconds > 0;

  useEffect(() => {
    if (lockSeconds <= 0) return;
    const timer = window.setInterval(() => {
      setLockSeconds((value) => (value <= 1 ? 0 : value - 1));
    }, 1000);
    return () => window.clearInterval(timer);
  }, [lockSeconds > 0]);

  const handleClose = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (submitting || locked) return;
    setError(null);
    if (needsReason && reason.trim().length < 3) {
      setError("Alasan selisih wajib diisi minimal 3 karakter.");
      return;
    }
    if (!/^\d{6}$/.test(pinValue)) {
      setError("PIN harus tepat 6 digit angka.");
      return;
    }
    const enteredPin = pinValue;
    setPinValue("");
    setSubmitting(true);
    try {
      const result = await cashSessionClose({
        cashSessionId: detail.cashSessionId,
        pin: enteredPin,
        reason: needsReason ? reason.trim() : null,
        idempotencyKey: idempotencyKey.get({
          cashSessionId: detail.cashSessionId,
          pin: enteredPin,
          reason: needsReason ? reason.trim() : null,
          cashierSession: cashierSession ?? null,
        }),
        cashierSession,
      });
      idempotencyKey.reset();
      onClosed({
        closedAt: result.closedAt,
        expectedAmount: result.expectedAmount,
        countedAmount: result.countedAmount,
        difference: result.difference,
        differenceReason: result.differenceReason,
      });
    } catch (cause) {
      if (handleSessionError(cause)) return;
      const details = errorDetails(cause);
      const remaining = details?.locked_seconds_remaining;
      if (errorCode(cause) === "CSH05") {
        onReloadWithNotice(errorMessage(cause, "Hitung uang fisik terlebih dahulu."));
      } else if (typeof remaining === "number" && remaining > 0) {
        setLockSeconds(Math.ceil(remaining));
        setError(`PIN terkunci. Coba lagi dalam ${Math.ceil(remaining)} detik.`);
      } else {
        setError(errorMessage(cause, "Gagal menutup sesi kas."));
      }
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <div className="space-y-5">
      <Card>
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div>
            <StatusBadge kind="warning">Sudah Dihitung — Baca Saja</StatusBadge>
            <h2 className="mt-3 text-lg font-semibold text-on-surface">
              Hasil Hitungan Fisik
            </h2>
            <p className="mt-1 text-sm text-on-surface-variant">
              Dibuka {formatDateTimeWIB(detail.openedAt)} oleh {detail.openedByName}
            </p>
            {closeReminder ? (
              <p className="mt-1 flex items-center gap-2 text-sm text-on-surface-variant">
                <Clock aria-hidden="true" size={16} />
                Pengingat tutup kas: {closeReminder} WIB
              </p>
            ) : null}
          </div>
        </div>
        <dl className="mt-4 grid gap-3 sm:grid-cols-3">
          <div className="rounded-sm bg-surface-container-low p-3">
            <dt className="text-sm text-on-surface-variant">Saldo sistem</dt>
            <dd className="mt-1 text-lg font-semibold tabular-nums text-on-surface">
              {formatRupiah(expected)}
            </dd>
          </div>
          <div className="rounded-sm bg-surface-container-low p-3">
            <dt className="text-sm text-on-surface-variant">Hitungan fisik</dt>
            <dd className="mt-1 text-lg font-semibold tabular-nums text-on-surface">
              {formatRupiah(counted)}
            </dd>
          </div>
          <div className="rounded-sm bg-surface-container-low p-3">
            <dt className="text-sm text-on-surface-variant">Selisih</dt>
            <dd
              className={`mt-1 text-lg font-semibold tabular-nums ${
                needsReason ? "text-error" : "text-on-surface"
              }`}
            >
              {formatRupiah(difference)}
            </dd>
          </div>
        </dl>
      </Card>

      <Card>
        <h3 className="mb-2 text-base font-semibold text-on-surface">
          Pergerakan Kas Sesi Ini
        </h3>
        <MovementList movements={detail.movements} />
      </Card>

      <Card>
        <form onSubmit={(event) => void handleClose(event)} className="space-y-4">
          <div>
            <h3 className="text-base font-semibold text-on-surface">Tutup Kas</h3>
            <p className="mt-1 text-sm text-on-surface-variant">
              {needsReason
                ? "Terdapat selisih. Isi alasan selisih lalu masukkan PIN Anda sendiri untuk menutup sesi."
                : "Masukkan PIN Anda sendiri untuk menutup sesi kas."}
            </p>
          </div>

          {needsReason ? (
            <TextareaField
              label="Alasan selisih"
              value={reason}
              onChange={(event) => setReason(event.currentTarget.value)}
              helperText="Wajib diisi minimal 3 karakter."
              disabled={submitting || locked}
            />
          ) : null}

          <div className="flex flex-col gap-2">
            <p className="text-sm font-semibold text-on-surface">PIN Anda</p>
            <PinPad
              value={pinValue}
              onChange={setPinValue}
              disabled={submitting || locked}
              label="PIN tutup kas"
            />
          </div>

          {locked ? (
            <p role="alert" className="text-sm text-error">
              PIN terkunci. Coba lagi dalam {lockSeconds} detik.
            </p>
          ) : error ? (
            <p
              role="alert"
              className="rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
            >
              {error}
            </p>
          ) : null}

          <Button
            type="submit"
            variant="danger"
            className="w-full"
            disabled={submitting || locked || pinValue.length !== 6}
          >
            {submitting ? "Menutup..." : "Tutup Kas"}
          </Button>
          <Button
            variant="outlined"
            className="w-full"
            onClick={onChanged}
            disabled={submitting}
          >
            Muat Ulang Status
          </Button>
        </form>
      </Card>
    </div>
  );
}

// ---------------------------------------------------------------------------
// Riwayat sesi (OWNER/ADMIN)
// ---------------------------------------------------------------------------

function statusKind(status: string): "success" | "warning" | "neutral" {
  if (status === "OPEN") return "success";
  if (status === "COUNTED") return "warning";
  return "neutral";
}

function RiwayatSesi({ refreshTick }: { refreshTick: number }) {
  const [items, setItems] = useState<CashSessionListItem[]>([]);
  const [total, setTotal] = useState(0);
  const [offset, setOffset] = useState(0);
  const [statusFilter, setStatusFilter] = useState<
    "ALL" | "OPEN" | "COUNTED" | "CLOSED"
  >("ALL");
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [retryTick, setRetryTick] = useState(0);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void cashSessionList({
      limit: HISTORY_PAGE_SIZE,
      offset,
      status: statusFilter === "ALL" ? null : statusFilter,
    })
      .then((page) => {
        if (!active) return;
        setItems(page.items);
        setTotal(page.total);
      })
      .catch((cause: unknown) => {
        if (active) {
          setError(errorMessage(cause, "Gagal memuat riwayat sesi kas."));
        }
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [offset, statusFilter, refreshTick, retryTick]);

  const hasPrev = offset > 0;
  const hasNext = offset + HISTORY_PAGE_SIZE < total;

  return (
    <Card>
      <div className="flex flex-wrap items-center justify-between gap-3">
        <h2 className="flex items-center gap-2 text-lg font-semibold text-on-surface">
          <History aria-hidden="true" size={19} />
          Riwayat Sesi Kas
        </h2>
        <div className="w-full sm:w-52">
          <SelectField
            label="Filter status"
            value={statusFilter}
            onChange={(event) => {
              setStatusFilter(
                event.currentTarget.value as
                  | "ALL"
                  | "OPEN"
                  | "COUNTED"
                  | "CLOSED",
              );
              setOffset(0);
            }}
          >
            <option value="ALL">Semua status</option>
            <option value="OPEN">Terbuka</option>
            <option value="COUNTED">Sudah Dihitung</option>
            <option value="CLOSED">Ditutup</option>
          </SelectField>
        </div>
      </div>

      {loading ? (
        <Skeleton className="mt-4" lines={4} />
      ) : error ? (
        <div
          role="alert"
          className="mt-4 flex flex-col gap-3 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
        >
          <span>{error}</span>
          <Button variant="outlined" onClick={() => setRetryTick((v) => v + 1)}>
            Coba lagi
          </Button>
        </div>
      ) : items.length === 0 ? (
        <p className="mt-4 text-sm text-on-surface-variant">
          Belum ada riwayat sesi kas.
        </p>
      ) : (
        <>
          <div className="mt-4 overflow-x-auto">
            <table className="w-full min-w-[760px] border-collapse text-left text-sm">
              <caption className="sr-only">Riwayat sesi kas</caption>
              <thead>
                <tr className="border-b border-outline-variant text-on-surface-variant">
                  <th scope="col" className="py-2 pr-3 font-semibold">Dibuka</th>
                  <th scope="col" className="py-2 pr-3 font-semibold">Ditutup</th>
                  <th scope="col" className="py-2 pr-3 font-semibold">Dibuka oleh</th>
                  <th scope="col" className="py-2 pr-3 font-semibold">Status</th>
                  <th scope="col" className="py-2 pr-3 font-semibold">Saldo sistem</th>
                  <th scope="col" className="py-2 pr-3 font-semibold">Hitungan</th>
                  <th scope="col" className="py-2 pr-3 font-semibold">Selisih</th>
                  <th scope="col" className="py-2 font-semibold">Alasan selisih</th>
                </tr>
              </thead>
              <tbody>
                {items.map((item) => (
                  <tr key={item.cashSessionId} className="border-b border-outline-variant align-top">
                    <td className="py-3 pr-3 tabular-nums">{formatDateTimeWIB(item.openedAt)}</td>
                    <td className="py-3 pr-3 tabular-nums">
                      {item.closedAt ? formatDateTimeWIB(item.closedAt) : "—"}
                    </td>
                    <td className="py-3 pr-3">
                      {item.openedByName}
                      {item.closedAt && item.closedByName ? (
                        <span className="block text-xs text-on-surface-variant">
                          Ditutup oleh {item.closedByName}
                        </span>
                      ) : null}
                    </td>
                    <td className="py-3 pr-3">
                      <StatusBadge kind={statusKind(item.status)}>
                        {STATUS_LABELS[item.status] ?? item.status}
                      </StatusBadge>
                    </td>
                    <td className="py-3 pr-3 tabular-nums">
                      {item.status === "CLOSED" && item.expectedAmount !== null
                        ? formatRupiah(item.expectedAmount)
                        : "—"}
                    </td>
                    <td className="py-3 pr-3 tabular-nums">
                      {item.status === "CLOSED" && item.countedAmount !== null
                        ? formatRupiah(item.countedAmount)
                        : "—"}
                    </td>
                    <td
                      className={`py-3 pr-3 font-semibold tabular-nums ${
                        item.status === "CLOSED" &&
                        item.difference !== null &&
                        item.difference !== "0"
                          ? "text-error"
                          : ""
                      }`}
                    >
                      {item.status === "CLOSED" && item.difference !== null
                        ? formatRupiah(item.difference)
                        : "—"}
                    </td>
                    <td className="py-3">
                      {item.status === "CLOSED" &&
                      item.difference !== null &&
                      item.difference !== "0"
                        ? (item.differenceReason ?? "—")
                        : "—"}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <div className="mt-3 flex flex-wrap items-center justify-between gap-2 text-sm text-on-surface-variant">
            <span>
              Menampilkan {offset + 1}–{offset + items.length} dari {total} sesi
            </span>
            <div className="flex gap-2">
              <Button
                variant="outlined"
                disabled={!hasPrev}
                onClick={() => setOffset(Math.max(0, offset - HISTORY_PAGE_SIZE))}
              >
                Sebelumnya
              </Button>
              <Button
                variant="outlined"
                disabled={!hasNext}
                onClick={() => setOffset(offset + HISTORY_PAGE_SIZE)}
              >
                Berikutnya
              </Button>
            </div>
          </div>
        </>
      )}
    </Card>
  );
}
