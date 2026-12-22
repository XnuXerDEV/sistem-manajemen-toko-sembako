import {
  useEffect,
  useMemo,
  useRef,
  useState,
  type FormEvent,
} from "react";
import { Link, useNavigate, useParams } from "react-router-dom";
import { ArrowLeft, CheckCircle2, ShieldCheck } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { ApprovalModal } from "../components/ApprovalModal";
import { useCashierSession } from "../components/CashierSessionContext";
import { useCashierSessionGuard } from "../components/useCashierSessionGuard";
import { AccessDenied } from "../components/ui/AccessDenied";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { ErrorState } from "../components/ui/ErrorState";
import { TextareaField } from "../components/ui/FormFields";
import { Modal } from "../components/ui/Modal";
import { Skeleton } from "../components/ui/Skeleton";
import {
  SaleReturnServiceError,
  saleVoid,
  saleVoidPreview,
  type SaleVoidApprovalRequired,
  type SaleVoidPreviewResult,
  type SaleVoidResult,
} from "../services/saleReturnService";
import { formatDateTimeWIB, formatRupiah } from "../utils/formatters";
import { usePayloadIdempotencyKey } from "../utils/idempotency";
import { CashierSessionRequired } from "./ReceivablesPage";
import {
  SALES_TXT_REASON_ERROR,
  errorMessage,
  isPositiveMoney,
  reasonLength,
} from "./saleReturnShared";

const CASH_WARNING_MESSAGES: Record<string, string> = {
  CSH03: "Buka kas terlebih dahulu.",
  CSH02: "Saldo kas laci tidak cukup.",
};

type SessionParams = {
  cashierSessionId: string;
  epoch: number | string;
} | null;

export function SaleVoidPage() {
  const { saleId = "" } = useParams();
  const { user } = useAuth();
  const isCashier = user?.role === "CASHIER";
  const { active } = useCashierSession();
  const cashierSession = useMemo<SessionParams>(
    () =>
      isCashier && active
        ? { cashierSessionId: active.sessionId, epoch: active.epoch }
        : null,
    [isCashier, active],
  );

  if (isCashier && !cashierSession) {
    return <CashierSessionRequired />;
  }
  return (
    <SaleVoidContent
      saleId={saleId}
      isCashier={isCashier}
      cashierSession={cashierSession}
    />
  );
}

function SaleVoidContent({
  saleId,
  isCashier,
  cashierSession,
}: {
  saleId: string;
  isCashier: boolean;
  cashierSession: SessionParams;
}) {
  const navigate = useNavigate();
  const handleSessionError = useCashierSessionGuard();

  const [preview, setPreview] = useState<SaleVoidPreviewResult | null>(null);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [loadErrorCode, setLoadErrorCode] = useState<string | null>(null);
  const [blocked, setBlocked] = useState<{
    message: string;
    reason: string | null;
  } | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

  const [reason, setReason] = useState("");
  const [reasonTouched, setReasonTouched] = useState(false);

  const [pendingApproval, setPendingApproval] =
    useState<SaleVoidApprovalRequired | null>(null);
  const [approvalOpen, setApprovalOpen] = useState(false);
  const [confirmOpen, setConfirmOpen] = useState(false);
  const [submitting, setSubmitting] = useState(false);
  const [formError, setFormError] = useState<string | null>(null);
  const [formErrorCode, setFormErrorCode] = useState<string | null>(null);
  const [serverBlocked, setServerBlocked] = useState<string | null>(null);
  const [success, setSuccess] = useState<SaleVoidResult | null>(null);

  const idempotencyKey = usePayloadIdempotencyKey();
  const retrySubmitRef = useRef<(() => void) | null>(null);
  const submittingRef = useRef(false);

  const sessionId = cashierSession?.cashierSessionId ?? null;
  const sessionEpoch =
    cashierSession == null ? null : String(cashierSession.epoch);

  useEffect(() => {
    let active = true;
    if (saleId.trim() === "") {
      setLoading(false);
      setPreview(null);
      setLoadError("ID penjualan tidak valid.");
      setLoadErrorCode(null);
      return;
    }
    setLoading(true);
    setLoadError(null);
    setLoadErrorCode(null);
    setBlocked(null);
    void saleVoidPreview(saleId, cashierSession)
      .then((result) => {
        if (!active) return;
        setPreview(result);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        if (handleSessionError(cause)) return;
        setPreview(null);
        const serviceError =
          cause instanceof SaleReturnServiceError ? cause : null;
        if (serviceError?.code === "SAL02") {
          const rawReason = serviceError.details?.reason;
          setBlocked({
            message: errorMessage(cause, "Penjualan tidak dapat dibatalkan."),
            reason: typeof rawReason === "string" ? rawReason : null,
          });
          setLoadError(null);
          setLoadErrorCode(null);
          return;
        }
        setLoadError(errorMessage(cause, "Gagal memuat pratinjau pembatalan."));
        setLoadErrorCode(serviceError?.code ?? null);
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
    // cashierSession dibandingkan lewat nilai primitifnya.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [saleId, reloadTick, sessionId, sessionEpoch, handleSessionError]);

  const cashRefundPositive = isPositiveMoney(preview?.cashRefund);
  const previewCashReason =
    preview && cashRefundPositive && preview.canVoid === false
      ? preview.reason
      : null;
  const previewCashMessage =
    previewCashReason && CASH_WARNING_MESSAGES[previewCashReason]
      ? CASH_WARNING_MESSAGES[previewCashReason]
      : previewCashReason
        ? "Transaksi tidak dapat dibatalkan saat ini."
        : null;

  const trimmedReason = reason.trim();
  const reasonLen = reasonLength(reason);
  const reasonError =
    reasonTouched && (reasonLen < 3 || reasonLen > 500)
      ? SALES_TXT_REASON_ERROR
      : null;

  async function executeVoid(approvalId: string | null) {
    if (submittingRef.current) return;
    if (!preview || !preview.canVoid) return;
    const requestReason = trimmedReason;
    const key = idempotencyKey.get({
      sale_id: saleId,
      reason: requestReason,
      approval_id: approvalId,
      cashier_session_id: sessionId,
      epoch: sessionEpoch,
    });
    submittingRef.current = true;
    setSubmitting(true);
    setFormError(null);
    setFormErrorCode(null);
    retrySubmitRef.current = null;
    try {
      const saved = await saleVoid({
        saleId,
        reason: requestReason,
        approvalId,
        idempotencyKey: key,
        cashierSession,
      });
      idempotencyKey.reset();
      setApprovalOpen(false);
      setPendingApproval(null);
      setConfirmOpen(false);
      setSuccess(saved);
    } catch (cause: unknown) {
      const serviceError =
        cause instanceof SaleReturnServiceError ? cause : null;
      const code = serviceError?.code ?? null;
      if (handleSessionError(cause)) return;
      setConfirmOpen(false);
      const message = errorMessage(cause, "Gagal membatalkan transaksi.");
      setFormError(message);
      setFormErrorCode(code);
      if (code === "SAL02") {
        setServerBlocked(message);
      } else if (code && code.startsWith("APR")) {
        const required = preview.approvalsRequired[0] ?? null;
        if (required) {
          setPendingApproval(required);
          setApprovalOpen(true);
        }
      } else if (code !== "SAL04" && code !== "AUTH2") {
        const noAutoRetry =
          code === "SAL02" ||
          code === "CSH03" ||
          code === "IDE01" ||
          (code !== null && code.startsWith("APR"));
        if (!noAutoRetry) {
          retrySubmitRef.current = () => void executeVoid(approvalId);
        }
      }
    } finally {
      submittingRef.current = false;
      setSubmitting(false);
    }
  }

  const handleSubmit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setFormError(null);
    setFormErrorCode(null);
    retrySubmitRef.current = null;
    if (!preview || !preview.canVoid || serverBlocked) return;
    if (reasonLen < 3 || reasonLen > 500) {
      setReasonTouched(true);
      setFormError(SALES_TXT_REASON_ERROR);
      return;
    }
    if (isCashier) {
      const required = preview.approvalsRequired[0] ?? null;
      if (!required) {
        void executeVoid(null);
        return;
      }
      setPendingApproval(required);
      setApprovalOpen(true);
    } else {
      setConfirmOpen(true);
    }
  };

  const handleRetry = () => {
    const retry = retrySubmitRef.current;
    if (retry) retry();
  };

  if (loading) {
    return (
      <div className="mx-auto max-w-4xl space-y-3">
        <Skeleton className="h-10 w-48" />
        <Skeleton className="h-24 w-full" />
        <Skeleton className="h-64 w-full" />
      </div>
    );
  }

  if (loadError) {
    if (loadErrorCode === "AUTH2") {
      return (
        <AccessDenied
          description={loadError}
          onBack={() => navigate("/penjualan")}
        />
      );
    }
    return (
      <div className="mx-auto max-w-3xl space-y-4">
        <Card>
          <h1 className="mb-2 text-xl font-semibold text-on-surface">
            Batalkan Transaksi
          </h1>
          <ErrorState
            description={loadError}
            onRetry={() => setReloadTick((value) => value + 1)}
            retryLabel="Coba lagi"
          />
        </Card>
      </div>
    );
  }

  if (success) {
    return (
      <section
        className="mx-auto max-w-3xl space-y-5"
        aria-labelledby="sale-void-success-title"
      >
        <Card className="space-y-4 border-success/40">
          <div className="flex items-start gap-3">
            <CheckCircle2
              aria-hidden="true"
              className="mt-0.5 text-success"
              size={22}
            />
            <div className="min-w-0 flex-1 space-y-1">
              <h1
                id="sale-void-success-title"
                role="status"
                className="text-xl font-semibold text-on-surface"
              >
                Transaksi Dibatalkan
              </h1>
              <p className="font-mono text-sm font-semibold text-on-surface">
                {success.voidNumber}
              </p>
              <p className="text-sm text-on-surface">
                Pengembalian tunai {formatRupiah(success.cashRefund)} ·
                Non-tunai {formatRupiah(success.nonCashRefund)} · Piutang
                dibatalkan {formatRupiah(success.creditCancelled)}.
              </p>
              <p className="text-sm text-on-surface-variant">
                {success.saleNumber} · {formatDateTimeWIB(success.voidedAt)}
              </p>
            </div>
          </div>
          <dl className="space-y-2 border-t border-outline-variant pt-3 text-sm">
            <div className="flex justify-between gap-3">
              <dt className="text-on-surface-variant">Total transaksi</dt>
              <dd className="tabular-nums">
                {formatRupiah(success.totalFinal)}
              </dd>
            </div>
            <div className="flex justify-between gap-3">
              <dt className="text-on-surface-variant">
                QRIS dikembalikan (di luar laci)
              </dt>
              <dd className="tabular-nums">
                {formatRupiah(success.nonCashRefundQris)}
              </dd>
            </div>
            <div className="flex justify-between gap-3">
              <dt className="text-on-surface-variant">
                Transfer dikembalikan (di luar laci)
              </dt>
              <dd className="tabular-nums">
                {formatRupiah(success.nonCashRefundTransfer)}
              </dd>
            </div>
            <div className="flex justify-between gap-3">
              <dt className="text-on-surface-variant">Alasan</dt>
              <dd className="text-right">{success.reason}</dd>
            </div>
          </dl>
          <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
            <Link
              to={`/penjualan/${success.saleId}`}
              className="inline-flex min-h-11 items-center justify-center rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
            >
              Kembali ke Detail Penjualan
            </Link>
            <Link
              to={`/penjualan/dibatalkan/${success.voidId}`}
              className="inline-flex min-h-11 items-center justify-center rounded-sm bg-primary px-4 font-semibold text-on-primary"
            >
              Lihat Detail Pembatalan
            </Link>
          </div>
        </Card>
      </section>
    );
  }

  if (blocked) {
    return (
      <section
        className="mx-auto max-w-3xl space-y-5"
        aria-labelledby="sale-void-title"
      >
        <div>
          <Link
            to={`/penjualan/${saleId}`}
            className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
          >
            <ArrowLeft aria-hidden="true" size={17} />
            Kembali ke Detail Penjualan
          </Link>
        </div>
        <div>
          <h1
            id="sale-void-title"
            className="text-2xl font-semibold text-on-surface"
          >
            Batalkan Transaksi
          </h1>
        </div>
        <Card className="space-y-4">
          <div
            role="alert"
            className="space-y-2 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
          >
            <p>{blocked.message}</p>
          </div>
          <Button
            type="button"
            variant="danger"
            className="w-full"
            disabled
          >
            {isCashier ? "Minta Persetujuan" : "Batalkan Transaksi"}
          </Button>
        </Card>
      </section>
    );
  }

  if (!preview) return null;

  const canSubmit = preview.canVoid && !serverBlocked;
  const repeatedApproval = preview.approvalsRequired[0] ?? null;

  return (
    <section
      className="mx-auto max-w-4xl space-y-5"
      aria-labelledby="sale-void-title"
    >
      <div>
        <Link
          to={`/penjualan/${saleId}`}
          className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
        >
          <ArrowLeft aria-hidden="true" size={17} />
          Kembali ke Detail Penjualan
        </Link>
      </div>

      <div>
        <h1
          id="sale-void-title"
          className="text-2xl font-semibold text-on-surface"
        >
          Batalkan Transaksi – {preview.saleNumber}
        </h1>
        <p className="mt-1 text-sm text-on-surface-variant">
          Pembatalan hanya dapat dilakukan pada hari yang sama dengan
          penjualan.
        </p>
      </div>

      <Card className="border-error/40">
        <p className="text-sm font-semibold text-on-error-container">
          Membatalkan membalik SELURUH transaksi. Untuk sebagian, gunakan
          Retur.
        </p>
      </Card>

      <form onSubmit={handleSubmit} className="space-y-5" noValidate>
        <Card className="space-y-3">
          <h2 className="text-lg font-semibold text-on-surface">
            Rincian yang Dikembalikan
          </h2>
          <dl className="space-y-2 text-sm">
            <div className="flex justify-between gap-3">
              <dt className="text-on-surface-variant">
                Tunai dikembalikan dari laci
              </dt>
              <dd className="font-semibold tabular-nums text-on-surface">
                {formatRupiah(preview.cashRefund)}
              </dd>
            </div>
            <div className="flex justify-between gap-3">
              <dt className="text-on-surface-variant">
                QRIS/Transfer dikembalikan di luar laci (catat manual)
              </dt>
              <dd className="font-semibold tabular-nums text-on-surface">
                {formatRupiah(preview.nonCashRefundTotal)}
              </dd>
            </div>
            {isPositiveMoney(preview.nonCashRefund.qris) ||
            isPositiveMoney(preview.nonCashRefund.transfer) ? (
              <div className="flex justify-between gap-3 text-xs text-on-surface-variant">
                <dt>
                  QRIS {formatRupiah(preview.nonCashRefund.qris)} · Transfer{" "}
                  {formatRupiah(preview.nonCashRefund.transfer)}
                </dt>
                <dd />
              </div>
            ) : null}
            <div className="flex justify-between gap-3">
              <dt className="text-on-surface-variant">Piutang dibatalkan</dt>
              <dd className="font-semibold tabular-nums text-on-surface">
                {formatRupiah(preview.creditCancelled)}
              </dd>
            </div>
            <div className="flex justify-between gap-3">
              <dt className="text-on-surface-variant">Stok</dt>
              <dd className="text-on-surface">Stok kembali ke batch asal</dd>
            </div>
          </dl>
        </Card>

        <Card className="space-y-4">
          <TextareaField
            label="Alasan pembatalan (wajib, min 3 huruf)"
            value={reason}
            onChange={(event) => {
              setReason(event.currentTarget.value);
              setFormError(null);
              setFormErrorCode(null);
            }}
            onBlur={() => setReasonTouched(true)}
            error={reasonError ?? undefined}
            helperText="Wajib diisi, minimal 3 karakter."
            disabled={submitting}
          />
        </Card>

        {previewCashMessage ? (
          <div
            role="alert"
            className="flex flex-wrap items-center gap-3 rounded-sm border border-warning/40 bg-warning-container p-3 text-sm text-on-warning-container"
          >
            <span>{previewCashMessage}</span>
            {previewCashReason === "CSH03" ? (
              <Link
                to="/kas"
                className="inline-flex min-h-11 items-center font-semibold underline"
              >
                Buka Kas
              </Link>
            ) : null}
          </div>
        ) : null}

        {serverBlocked ? (
          <div
            role="alert"
            className="rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
          >
            {serverBlocked}
          </div>
        ) : null}

        {formError && formError !== serverBlocked ? (
          <div
            role="alert"
            className="space-y-2 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
          >
            <p>{formError}</p>
            {formErrorCode === "CSH03" && cashRefundPositive ? (
              <Link
                to="/kas"
                className="inline-flex min-h-11 items-center font-semibold underline"
              >
                Buka Kas
              </Link>
            ) : null}
            {retrySubmitRef.current ? (
              <Button variant="outlined" onClick={handleRetry}>
                Coba lagi
              </Button>
            ) : null}
          </div>
        ) : null}

        {isCashier && repeatedApproval ? (
          <p className="text-sm text-on-surface-variant">
            Pembatalan ini memerlukan persetujuan Pemilik/Admin sebelum
            disimpan.
          </p>
        ) : null}

        <Button
          type="submit"
          variant="danger"
          className="w-full"
          disabled={!canSubmit || submitting}
          icon={
            isCashier ? (
              <ShieldCheck aria-hidden="true" size={17} />
            ) : undefined
          }
        >
          {submitting
            ? "Membatalkan..."
            : isCashier
              ? "Minta Persetujuan"
              : "Batalkan Transaksi"}
        </Button>
      </form>

      {pendingApproval && preview ? (
        <ApprovalModal
          open={approvalOpen}
          action={pendingApproval.action}
          subject={pendingApproval.subject}
          amount={pendingApproval.amount}
          title="Persetujuan Pembatalan Transaksi"
          description="Minta Pemilik atau Admin memasukkan PIN 6 digit untuk menyetujui pembatalan transaksi ini."
          summary={`Pembatalan ${preview.saleNumber} · ${formatRupiah(
            preview.totalFinal,
          )}`}
          onApproved={(grant) => {
            setApprovalOpen(false);
            void executeVoid(grant.approvalId);
          }}
          onCancel={() => {
            setApprovalOpen(false);
            setPendingApproval(null);
          }}
        />
      ) : null}

      <Modal
        open={confirmOpen}
        onClose={() => {
          if (!submitting) setConfirmOpen(false);
        }}
        title="Konfirmasi Pembatalan Transaksi"
        description={`Transaksi ${preview.saleNumber} akan dibatalkan seluruhnya. Tindakan ini tidak dapat diurungkan.`}
        variant="warning"
      >
        <div className="space-y-3">
          <p className="text-sm text-on-surface">
            Pengembalian tunai{" "}
            <span className="font-semibold tabular-nums">
              {formatRupiah(preview.cashRefund)}
            </span>
            , non-tunai{" "}
            <span className="font-semibold tabular-nums">
              {formatRupiah(preview.nonCashRefundTotal)}
            </span>
            , piutang dibatalkan{" "}
            <span className="font-semibold tabular-nums">
              {formatRupiah(preview.creditCancelled)}
            </span>
            .
          </p>
          <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
            <Button
              variant="outlined"
              disabled={submitting}
              onClick={() => setConfirmOpen(false)}
            >
              Kembali
            </Button>
            <Button
              variant="danger"
              disabled={submitting}
              onClick={() => void executeVoid(null)}
            >
              {submitting ? "Membatalkan..." : "Ya, Batalkan"}
            </Button>
          </div>
        </div>
      </Modal>
    </section>
  );
}
