import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from "react";
import { Link, useParams } from "react-router-dom";
import { ArrowLeft, CheckCircle2, Receipt, ShieldCheck } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { ApprovalModal } from "../components/ApprovalModal";
import { useCashierSession } from "../components/CashierSessionContext";
import { useCashierSessionGuard } from "../components/useCashierSessionGuard";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { ErrorState } from "../components/ui/ErrorState";
import { SelectField, TextareaField, TextField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  ApprovalServiceError,
  type ApprovalGrant,
} from "../services/approvalService";
import {
  ReceivableServiceError,
  receivableCustomerGet,
  receivablePaymentRecord,
  type ReceivableCustomerDetail,
  type ReceivablePaymentResult,
} from "../services/receivableService";
import { usePayloadIdempotencyKey } from "../utils/idempotency";
import { formatDateTimeWIB, formatRupiah } from "../utils/formatters";
import { CashierSessionRequired } from "./ReceivablesPage";

function formatDateOnly(value: string): string {
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(value);
  if (match) return `${match[3]}-${match[2]}-${match[1]}`;
  return value;
}

function methodLabel(method: string): string {
  if (method === "CASH") return "Tunai";
  if (method === "TRANSFER") return "Transfer";
  return method;
}

function isPositiveIntegerText(value: string): boolean {
  return /^\d+$/.test(value) && BigInt(value) > 0n;
}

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

export function ReceivableDetailPage() {
  const { customerId = "" } = useParams();
  const { user } = useAuth();
  const isCashier = user?.role === "CASHIER";
  const { active: cashierSession } = useCashierSession();

  if (isCashier && !cashierSession) {
    return <CashierSessionRequired />;
  }
  return (
    <ReceivableDetailContent
      customerId={customerId}
      isCashier={isCashier}
      cashierSession={
        isCashier && cashierSession
          ? {
              cashierSessionId: cashierSession.sessionId,
              epoch: cashierSession.epoch,
            }
          : null
      }
    />
  );
}

function ReceivableDetailContent({
  customerId,
  isCashier,
  cashierSession,
}: {
  customerId: string;
  isCashier: boolean;
  cashierSession: { cashierSessionId: string; epoch: number | string } | null;
}) {
  const [detail, setDetail] = useState<ReceivableCustomerDetail | null>(null);
  const handleSessionError = useCashierSessionGuard();
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

  const [amount, setAmount] = useState("");
  const [method, setMethod] = useState<"CASH" | "TRANSFER">("CASH");
  const [note, setNote] = useState("");
  const [formError, setFormError] = useState<string | null>(null);
  const [needsCashSession, setNeedsCashSession] = useState(false);
  const [submitting, setSubmitting] = useState(false);
  const [approvalOpen, setApprovalOpen] = useState(false);
  const [result, setResult] = useState<ReceivablePaymentResult | null>(null);
  const approvalRef = useRef<CachedApproval | null>(null);
  const idempotencyKey = usePayloadIdempotencyKey();

  const reload = useCallback(() => setReloadTick((value) => value + 1), []);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setLoadError(null);
    void receivableCustomerGet(customerId)
      .then((data) => {
        if (active) setDetail(data);
      })
      .catch((cause: unknown) => {
        if (handleSessionError(cause)) return;
        if (active) {
          setLoadError(
            cause instanceof ReceivableServiceError
              ? cause.message
              : "Gagal memuat detail piutang pelanggan.",
          );
        }
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [customerId, reloadTick, handleSessionError]);

  const saleNumberById = useMemo(() => {
    const map = new Map<string, string>();
    for (const item of detail?.receivables ?? []) {
      map.set(item.receivableId, item.saleNumber);
    }
    return map;
  }, [detail]);

  if (loading && !detail) {
    return (
      <div className="mx-auto max-w-4xl space-y-3">
        <Skeleton className="h-10 w-48" />
        <Skeleton className="h-28 w-full" />
        <Skeleton className="h-48 w-full" />
      </div>
    );
  }
  if (loadError && !detail) {
    return <ErrorState description={loadError} onRetry={reload} />;
  }
  if (!detail) return null;

  const outstandingBig = BigInt(detail.outstanding);
  const hasOutstanding = outstandingBig > 0n;
  const amountText = amount.trim();
  const noteLength = Array.from(note).length;
  const subject = {
    op: "RECEIVABLE_PAYMENT",
    customer_id: detail.customerId,
    method,
  };

  const signatureFor = (amountValue: string) =>
    JSON.stringify({ subject, amount: amountValue });

  const validatePayment = (): string | null => {
    if (!isPositiveIntegerText(amountText)) {
      return "Jumlah pembayaran harus bilangan bulat Rupiah lebih dari 0.";
    }
    if (!hasOutstanding) {
      return "Tidak ada piutang terbuka untuk pelanggan ini.";
    }
    if (BigInt(amountText) > outstandingBig) {
      return "Pembayaran melebihi saldo piutang pelanggan.";
    }
    if (Array.from(note.trim()).length > 500) {
      return "Catatan maksimal 500 karakter.";
    }
    return null;
  };

  const executePayment = async (approvalId: string | null) => {
    setSubmitting(true);
    setFormError(null);
    setNeedsCashSession(false);
    try {
      const saved = await receivablePaymentRecord({
        customerId: detail.customerId,
        amount: amountText,
        method,
        approvalId,
        note: note.trim() || null,
        idempotencyKey: idempotencyKey.get({
          customerId: detail.customerId,
          amount: amountText,
          method,
          approvalId,
          note: note.trim() || null,
          cashierSession: cashierSession ?? null,
        }),
        cashierSession,
      });
      idempotencyKey.reset();
      approvalRef.current = null;
      setResult(saved);
      setAmount("");
      setNote("");
      reload();
    } catch (cause) {
      setResult(null);
      if (handleSessionError(cause)) return;
      if (
        cause instanceof ReceivableServiceError ||
        cause instanceof ApprovalServiceError ||
        (cause !== null &&
          typeof cause === "object" &&
          typeof (cause as { code?: unknown }).code === "string")
      ) {
        const typed = cause as {
          code?: string;
          details?: Record<string, unknown>;
          message?: string;
        };
        const code = typed.code;
        const details = typed.details;
        if (code === "CSH03") {
          setNeedsCashSession(true);
          setFormError("Buka kas terlebih dahulu.");
        } else if (code === "RCV01") {
          setFormError("Tidak ada piutang terbuka untuk pelanggan ini.");
          reload();
        } else if (code === "RCV02") {
          const total = details?.total_outstanding;
          setFormError(
            typeof total === "string" || typeof total === "number"
              ? `Pembayaran melebihi saldo piutang pelanggan. Saldo piutang saat ini ${formatRupiah(String(total))}.`
              : "Pembayaran melebihi saldo piutang pelanggan.",
          );
          reload();
        } else if (typeof code === "string" && code.startsWith("APR")) {
          approvalRef.current = null;
          setFormError(typed.message || "Persetujuan gagal.");
          setApprovalOpen(true);
        } else {
          setFormError(typed.message || "Gagal menyimpan pembayaran piutang.");
        }
      } else {
        setFormError("Gagal menyimpan pembayaran piutang.");
      }
    } finally {
      setSubmitting(false);
    }
  };

  const handleSubmit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setFormError(null);
    setNeedsCashSession(false);
    const validationError = validatePayment();
    if (validationError) {
      setFormError(validationError);
      return;
    }
    if (isCashier) {
      const signature = signatureFor(amountText);
      const cached = approvalRef.current;
      if (approvalStillValid(cached, signature)) {
        void executePayment(cached!.grant.approvalId);
      } else {
        approvalRef.current = null;
        setApprovalOpen(true);
      }
    } else {
      void executePayment(null);
    }
  };

  const onApproved = (grant: ApprovalGrant) => {
    approvalRef.current = { grant, signature: signatureFor(amountText) };
    setApprovalOpen(false);
    void executePayment(grant.approvalId);
  };

  return (
    <div className="mx-auto max-w-4xl space-y-5">
      <div className="flex flex-wrap items-center gap-3">
        <Link
          to="/piutang"
          className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant px-4 text-sm font-semibold text-on-surface hover:bg-surface-container-low"
        >
          <ArrowLeft aria-hidden="true" size={17} />
          Kembali ke Piutang
        </Link>
      </div>

      <div>
        <h1 className="text-2xl font-semibold text-on-surface">
          {detail.customerName}
        </h1>
        <p className="mt-1 text-sm text-on-surface-variant">
          {detail.customerPhone || "Tanpa nomor telepon"}
          {detail.customerCategory ? ` · ${detail.customerCategory}` : ""}
        </p>
      </div>

      <Card>
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div>
            <p className="text-sm text-on-surface-variant">Saldo piutang</p>
            <p className="mt-1 text-2xl font-semibold tabular-nums text-on-surface">
              {formatRupiah(detail.outstanding)}
            </p>
            <p className="mt-1 text-sm text-on-surface-variant">
              {detail.openReceivableCount} piutang terbuka
            </p>
          </div>
          <StatusBadge kind={detail.customerIsActive ? "success" : "neutral"}>
            {detail.customerIsActive ? "Pelanggan Aktif" : "Pelanggan Nonaktif"}
          </StatusBadge>
        </div>
        <p className="mt-3 text-sm text-on-surface-variant">
          Pembayaran piutang bukan penjualan baru.
        </p>
      </Card>

      {result ? (
        <Card className="border-success/40">
          <div className="flex items-start gap-3">
            <CheckCircle2 aria-hidden="true" className="mt-0.5 text-success" size={22} />
            <div className="min-w-0 flex-1 space-y-2">
              <p role="status" className="font-semibold text-on-surface">
                Pembayaran berhasil disimpan — {result.paymentNumber}
              </p>
              <p className="text-sm text-on-surface-variant">
                {formatRupiah(result.amount)} via {methodLabel(result.method)} ·{" "}
                {formatDateTimeWIB(result.paidAt)}
              </p>
              <ul className="space-y-1 text-sm">
                {result.allocations.map((allocation) => (
                  <li key={allocation.paymentId} className="flex flex-wrap justify-between gap-2">
                    <span>
                      {saleNumberById.get(allocation.receivableId) ?? allocation.receivableId} —{" "}
                      {formatRupiah(allocation.amount)} (sisa{" "}
                      {formatRupiah(allocation.remaining)})
                    </span>
                    <StatusBadge kind={allocation.status === "PAID" ? "success" : "warning"}>
                      {allocation.status === "PAID" ? "Lunas" : "Terbuka"}
                    </StatusBadge>
                  </li>
                ))}
              </ul>
              <p className="text-sm font-medium text-on-surface">
                Saldo tersisa: {formatRupiah(result.remainingTotalAfter)}
              </p>
            </div>
          </div>
        </Card>
      ) : null}

      <div className="grid gap-5 lg:grid-cols-2">
        <Card>
          <h2 className="flex items-center gap-2 text-lg font-semibold text-on-surface">
            <Receipt aria-hidden="true" size={18} />
            Daftar Piutang
          </h2>
          {detail.receivables.length === 0 ? (
            <p className="mt-3 text-sm text-on-surface-variant">
              Belum ada piutang untuk pelanggan ini.
            </p>
          ) : (
            <ul className="mt-3 divide-y divide-outline-variant">
              {detail.receivables.map((item) => (
                <li key={item.receivableId} className="py-3 first:pt-0 last:pb-0">
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <p className="font-semibold text-on-surface">{item.saleNumber}</p>
                    <StatusBadge kind={item.status === "PAID" ? "success" : "warning"}>
                      {item.status === "PAID" ? "Lunas" : "Terbuka"}
                    </StatusBadge>
                  </div>
                  <p className="mt-1 text-sm text-on-surface-variant">
                    {formatDateOnly(item.soldAt)} · Total kredit{" "}
                    {formatRupiah(item.originalAmount)} · Dibayar{" "}
                    {formatRupiah(item.paidTotal)} · Sisa {formatRupiah(item.remaining)}
                  </p>
                </li>
              ))}
            </ul>
          )}

          <h3 className="mt-6 text-base font-semibold text-on-surface">
            Riwayat Pembayaran
          </h3>
          {detail.payments.length === 0 ? (
            <p className="mt-2 text-sm text-on-surface-variant">
              Belum ada riwayat pembayaran.
            </p>
          ) : (
            <ul className="mt-2 divide-y divide-outline-variant">
              {detail.payments.map((payment) => (
                <li key={payment.paymentId} className="py-3 first:pt-0 last:pb-0">
                  <div className="flex flex-wrap justify-between gap-2">
                    <p className="font-medium text-on-surface">
                      {payment.paymentNumber}
                    </p>
                    <p className="font-semibold tabular-nums text-on-surface">
                      {formatRupiah(payment.amount)}
                    </p>
                  </div>
                  <p className="mt-1 text-sm text-on-surface-variant">
                    {formatDateTimeWIB(payment.paidAt)} · {methodLabel(payment.method)} ·{" "}
                    {payment.receivedByName} · {payment.saleNumber}
                  </p>
                  {payment.note ? (
                    <p className="mt-1 text-sm text-on-surface">{payment.note}</p>
                  ) : null}
                </li>
              ))}
            </ul>
          )}
        </Card>

        <Card>
          <h2 className="text-lg font-semibold text-on-surface">
            Terima Pembayaran
          </h2>
          <p className="mt-1 text-sm text-on-surface-variant">
            Pembayaran dialokasikan ke piutang tertua terlebih dahulu.
          </p>

          <form onSubmit={handleSubmit} className="mt-4 space-y-4">
            <div className="space-y-2">
              <TextField
                label="Jumlah pembayaran (Rp)"
                inputMode="numeric"
                autoComplete="off"
                value={amount}
                onChange={(event) =>
                  setAmount(event.currentTarget.value.replace(/\D/g, ""))
                }
                disabled={submitting || !hasOutstanding}
              />
              {hasOutstanding ? (
                <Button
                  variant="outlined"
                  onClick={() => setAmount(detail.outstanding)}
                  disabled={submitting}
                >
                  Lunasi {formatRupiah(detail.outstanding)}
                </Button>
              ) : null}
            </div>

            <SelectField
              label="Metode pembayaran"
              value={method}
              onChange={(event) => {
                const next = event.currentTarget.value as "CASH" | "TRANSFER";
                setMethod(next);
                setFormError(null);
                setNeedsCashSession(false);
              }}
              disabled={submitting}
            >
              <option value="CASH">Tunai</option>
              <option value="TRANSFER">Transfer</option>
            </SelectField>

            <TextareaField
              label="Catatan (opsional)"
              value={note}
              onChange={(event) => setNote(event.currentTarget.value)}
              helperText={`${noteLength}/500 karakter`}
              error={noteLength > 500 ? "Catatan maksimal 500 karakter." : undefined}
              disabled={submitting}
            />

            {amountText && hasOutstanding && isPositiveIntegerText(amountText) ? (
              <AllocationPreview
                detail={detail}
                amount={amountText}
              />
            ) : null}

            {formError ? (
              <div
                role="alert"
                className="space-y-2 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
              >
                <p>{formError}</p>
                {needsCashSession ? (
                  <Link
                    to="/kas"
                    className="inline-flex min-h-11 items-center font-semibold underline"
                  >
                    Buka halaman Kas
                  </Link>
                ) : null}
              </div>
            ) : null}

            <Button
              type="submit"
              className="w-full"
              disabled={submitting || !hasOutstanding}
              icon={isCashier ? <ShieldCheck aria-hidden="true" size={17} /> : undefined}
            >
              {submitting
                ? "Menyimpan..."
                : isCashier
                  ? "Minta Persetujuan"
                  : "Simpan Pembayaran"}
            </Button>
          </form>
        </Card>
      </div>

      <ApprovalModal
        open={approvalOpen}
        action="RECEIVABLE_PAYMENT"
        subject={subject}
        amount={amountText || "0"}
        title="Persetujuan Pembayaran Piutang"
        description="Minta Pemilik atau Admin memasukkan PIN untuk menyetujui pembayaran piutang ini."
        summary={`${detail.customerName} — ${formatRupiah(amountText || "0")} via ${methodLabel(method)}`}
        onApproved={onApproved}
        onCancel={() => setApprovalOpen(false)}
      />
    </div>
  );
}

function AllocationPreview({
  detail,
  amount,
}: {
  detail: ReceivableCustomerDetail;
  amount: string;
}) {
  const lines = useMemo(() => {
    let left = BigInt(amount);
    const output: Array<{
      receivableId: string;
      saleNumber: string;
      take: string;
      outcome: string;
    }> = [];
    const openItems = detail.receivables.filter((item) => BigInt(item.remaining) > 0n);
    for (const item of openItems) {
      if (left <= 0n) break;
      const remaining = BigInt(item.remaining);
      const take = remaining < left ? remaining : left;
      left -= take;
      const outcome =
        take === remaining ? "Lunas" : take > 0n ? "Sebagian" : "Tidak tersentuh";
      output.push({
        receivableId: item.receivableId,
        saleNumber: item.saleNumber,
        take: take.toString(),
        outcome,
      });
    }
    return output;
  }, [detail.receivables, amount]);

  return (
    <div className="rounded-sm border border-outline-variant bg-surface-container-low p-3 text-sm">
      <p className="font-semibold text-on-surface">
        Perkiraan alokasi (perkiraan; hasil resmi dari sistem)
      </p>
      <ul className="mt-2 space-y-1">
        {lines.map((line) => (
          <li key={line.receivableId} className="flex flex-wrap justify-between gap-2">
            <span>
              {line.saleNumber} — {line.outcome}
            </span>
            <span className="font-medium tabular-nums">{formatRupiah(line.take)}</span>
          </li>
        ))}
      </ul>
    </div>
  );
}
