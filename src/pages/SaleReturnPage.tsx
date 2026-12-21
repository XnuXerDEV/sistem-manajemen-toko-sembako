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
import { SelectField, TextareaField, TextField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  SaleReturnServiceError,
  saleReturnCreate,
  saleReturnPreview,
  saleReturnableGet,
  type SaleRefundMethod,
  type SaleReturnApprovalRequired,
  type SaleReturnCondition,
  type SaleReturnCreateResult,
  type SaleReturnItemInput,
  type SaleReturnPreviewResult,
  type SaleReturnableResult,
} from "../services/saleReturnService";
import { isoToDisplayDate } from "../utils/dates";
import {
  formatDateTimeWIB,
  formatQuantity,
  formatRupiah,
} from "../utils/formatters";
import { usePayloadIdempotencyKey } from "../utils/idempotency";
import { CashierSessionRequired } from "./ReceivablesPage";
import {
  REASON_ERROR,
  compareDecimal,
  conditionLabel,
  errorMessage,
  isPositiveMoney,
  methodLabel,
  parseQuantityInput,
  reasonLength,
} from "./saleReturnShared";

const PREVIEW_DEBOUNCE_MS = 300;

type SessionParams = {
  cashierSessionId: string;
  epoch: number | string;
} | null;

export function SaleReturnPage() {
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
    <SaleReturnContent
      saleId={saleId}
      isCashier={isCashier}
      cashierSession={cashierSession}
    />
  );
}

interface DraftRow {
  quantity: string;
  condition: SaleReturnCondition;
}

function SaleReturnContent({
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

  const [data, setData] = useState<SaleReturnableResult | null>(null);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [loadErrorCode, setLoadErrorCode] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

  const [drafts, setDrafts] = useState<Record<string, DraftRow>>({});
  const [refundMethod, setRefundMethod] = useState<SaleRefundMethod>("CASH");
  const [reason, setReason] = useState("");
  const [reasonTouched, setReasonTouched] = useState(false);

  const [previewState, setPreviewState] = useState<{
    signature: string;
    result: SaleReturnPreviewResult;
  } | null>(null);
  const [lastPreview, setLastPreview] = useState<SaleReturnPreviewResult | null>(
    null,
  );
  const [previewLoading, setPreviewLoading] = useState(false);
  const [previewError, setPreviewError] = useState<string | null>(null);
  const [previewErrorCode, setPreviewErrorCode] = useState<string | null>(null);
  const [previewReloadTick, setPreviewReloadTick] = useState(0);

  const [pendingApproval, setPendingApproval] =
    useState<SaleReturnApprovalRequired | null>(null);
  const [approvalOpen, setApprovalOpen] = useState(false);
  const [submitting, setSubmitting] = useState(false);
  const [formError, setFormError] = useState<string | null>(null);
  const [formErrorCode, setFormErrorCode] = useState<string | null>(null);
  const [needsCash, setNeedsCash] = useState(false);
  const [success, setSuccess] = useState<SaleReturnCreateResult | null>(null);

  const idempotencyKey = usePayloadIdempotencyKey();
  const previewSeqRef = useRef(0);
  const retrySubmitRef = useRef<(() => void) | null>(null);
  const submittingRef = useRef(false);

  const sessionId = cashierSession?.cashierSessionId ?? null;
  const sessionEpoch = cashierSession == null ? null : String(cashierSession.epoch);

  useEffect(() => {
    let active = true;
    if (saleId.trim() === "") {
      setLoading(false);
      setData(null);
      setLoadError("ID penjualan tidak valid.");
      setLoadErrorCode(null);
      return;
    }
    setLoading(true);
    setLoadError(null);
    setLoadErrorCode(null);
    void saleReturnableGet(saleId, cashierSession)
      .then((result) => {
        if (!active) return;
        setData(result);
        setDrafts(
          Object.fromEntries(
            result.items.map((item) => [
              item.saleItemId,
              { quantity: "", condition: "SELLABLE" as SaleReturnCondition },
            ]),
          ),
        );
      })
      .catch((cause: unknown) => {
        if (!active) return;
        if (handleSessionError(cause)) return;
        setData(null);
        setLoadError(errorMessage(cause, "Gagal memuat data retur."));
        setLoadErrorCode(
          cause instanceof SaleReturnServiceError ? (cause.code ?? null) : null,
        );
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

  const rows = useMemo(() => {
    if (!data) return [];
    return data.items.map((item) => {
      const draft = drafts[item.saleItemId] ?? {
        quantity: "",
        condition: "SELLABLE" as SaleReturnCondition,
      };
      const condition: SaleReturnCondition = isCashier
        ? "SELLABLE"
        : draft.condition;
      const parsed = parseQuantityInput(draft.quantity);
      let error: string | null = null;
      if (draft.quantity.trim() !== "") {
        if (!parsed.valid) {
          error = "Kuantitas harus angka positif maksimal 3 desimal.";
        } else if (compareDecimal(parsed.text, item.returnableQuantity) > 0) {
          error = `Kuantitas retur melebihi sisa yang dapat diretur (${formatQuantity(item.returnableQuantity)} ${item.unitName}).`;
        }
      }
      const selected =
        item.eligible && draft.quantity.trim() !== "" && parsed.valid && !error;
      return {
        item,
        quantity: draft.quantity,
        condition,
        parsed,
        error,
        selected,
      };
    });
  }, [data, drafts, isCashier]);

  const hasInvalidRow = rows.some((row) => row.error !== null);
  const selectedRows = rows.filter((row) => row.selected);
  const selectionKey = rows
    .map((row) =>
      row.selected
        ? `${row.item.saleItemId}|${row.parsed.text}|${row.condition}`
        : `${row.item.saleItemId}|-`,
    )
    .join(",");
  const previewItems = useMemo<SaleReturnItemInput[]>(
    () =>
      rows
        .filter((row) => row.selected)
        .map((row) => ({
          saleItemId: row.item.saleItemId,
          quantity: row.parsed.text,
          condition: row.condition,
        })),
    // selectionKey merangkum seluruh isi baris terpilih.
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [selectionKey],
  );

  const canPreview = Boolean(
    data?.eligible && selectedRows.length > 0 && !hasInvalidRow,
  );
  const previewSignature = `${saleId}|${refundMethod}|${selectionKey}|${sessionId ?? "manager"}|${sessionEpoch ?? ""}`;

  useEffect(() => {
    let cancelled = false;
    if (!canPreview) {
      previewSeqRef.current += 1;
      setPreviewState(null);
      setLastPreview(null);
      setPreviewLoading(false);
      setPreviewError(null);
      setPreviewErrorCode(null);
      return;
    }
    setPreviewLoading(true);
    setPreviewError(null);
    setPreviewErrorCode(null);
    const timer = window.setTimeout(() => {
      const sequence = ++previewSeqRef.current;
      void saleReturnPreview({
        saleId,
        items: previewItems,
        refundMethod,
        cashierSession,
      })
        .then((result) => {
          if (cancelled || sequence !== previewSeqRef.current) return;
          setPreviewState({ signature: previewSignature, result });
          setLastPreview(result);
        })
        .catch((cause: unknown) => {
          if (cancelled || sequence !== previewSeqRef.current) return;
          setPreviewState(null);
          if (handleSessionError(cause)) return;
          const code =
            cause instanceof SaleReturnServiceError
              ? (cause.code ?? null)
              : null;
          setPreviewErrorCode(code);
          if (code === "CSH03") {
            setPreviewError("Buka kas terlebih dahulu.");
          } else if (code === "CSH02") {
            setPreviewError("Saldo kas laci tidak cukup.");
          } else {
            setPreviewError(
              errorMessage(cause, "Gagal memuat pratinjau retur."),
            );
          }
        })
        .finally(() => {
          if (!cancelled && sequence === previewSeqRef.current) {
            setPreviewLoading(false);
          }
        });
    }, PREVIEW_DEBOUNCE_MS);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
    // previewSignature & previewItems sudah mewakili isi permintaan.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [
    previewSignature,
    canPreview,
    previewReloadTick,
    handleSessionError,
  ]);

  const effectivePreview =
    previewState && previewState.signature === previewSignature
      ? previewState.result
      : null;
  const displayPreview = effectivePreview ?? lastPreview;

  const trimmedReason = reason.trim();
  const reasonLen = reasonLength(reason);
  const reasonError =
    reasonTouched && (reasonLen < 3 || reasonLen > 500)
      ? REASON_ERROR
      : null;

  const itemsRefundTotal = useMemo(() => {
    if (!displayPreview) return "0";
    let total = 0n;
    for (const item of displayPreview.items) {
      total += BigInt(item.refundAmount);
    }
    return total.toString();
  }, [displayPreview]);

  const updateDraft = (saleItemId: string, patch: Partial<DraftRow>) => {
    setDrafts((current) => {
      const previous = current[saleItemId] ?? {
        quantity: "",
        condition: "SELLABLE" as SaleReturnCondition,
      };
      const next = { ...previous, ...patch };
      return { ...current, [saleItemId]: next };
    });
    setFormError(null);
    setFormErrorCode(null);
    setNeedsCash(false);
  };

  const cashUnavailable =
    refundMethod === "CASH" &&
    effectivePreview !== null &&
    !effectivePreview.canSubmit;
  const needsOpenCash =
    refundMethod === "CASH" &&
    effectivePreview !== null &&
    !effectivePreview.cashSessionOpen;
  const cashMessage = needsOpenCash
    ? "Buka kas terlebih dahulu."
    : cashUnavailable
      ? "Saldo kas laci tidak cukup."
      : null;

  async function executeCreate(approvalId: string | null) {
    if (submittingRef.current || !effectivePreview) return;
    const requestItems: SaleReturnItemInput[] = previewItems.map((item) => ({
      ...item,
    }));
    const requestMethod = refundMethod;
    const requestReason = trimmedReason;
    const key = idempotencyKey.get({
      sale_id: saleId,
      items: requestItems.map((item) => ({
        sale_item_id: item.saleItemId,
        quantity: item.quantity,
        condition: item.condition,
      })),
      refund_method: requestMethod,
      reason: requestReason,
      approval_id: approvalId,
      cashier_session_id: sessionId,
      epoch: sessionEpoch,
    });
    submittingRef.current = true;
    setSubmitting(true);
    setFormError(null);
    setFormErrorCode(null);
    setNeedsCash(false);
    retrySubmitRef.current = null;
    try {
      const saved = await saleReturnCreate({
        saleId,
        items: requestItems,
        refundMethod: requestMethod,
        reason: requestReason,
        approvalId,
        idempotencyKey: key,
        cashierSession,
      });
      idempotencyKey.reset();
      setApprovalOpen(false);
      setPendingApproval(null);
      setSuccess(saved);
    } catch (cause: unknown) {
      const serviceError =
        cause instanceof SaleReturnServiceError ? cause : null;
      const code = serviceError?.code ?? null;
      if (handleSessionError(cause)) return;
      setFormError(errorMessage(cause, "Gagal menyimpan retur penjualan."));
      setFormErrorCode(code);
      if (code === "CSH03") {
        setNeedsCash(true);
      } else if (code === "CSH02") {
        setNeedsCash(false);
        retrySubmitRef.current = () => void executeCreate(approvalId);
      } else if (code && code.startsWith("APR")) {
        const required = effectivePreview?.approvalsRequired[0] ?? null;
        if (required) {
          setPendingApproval(required);
          setApprovalOpen(true);
        }
      } else if (code === "RET01" || code === "RET02" || code === "RET03") {
        setPreviewReloadTick((value) => value + 1);
        setReloadTick((value) => value + 1);
      } else if (code === "IDE01") {
        setPreviewReloadTick((value) => value + 1);
      } else if (code === "RET04") {
        setPreviewReloadTick((value) => value + 1);
        retrySubmitRef.current = () => void executeCreate(approvalId);
      } else {
        retrySubmitRef.current = () => void executeCreate(approvalId);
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
    setNeedsCash(false);
    retrySubmitRef.current = null;
    if (!data || !data.eligible) return;
    if (reasonLen < 3 || reasonLen > 500) {
      setReasonTouched(true);
      setFormError(REASON_ERROR);
      return;
    }
    if (!effectivePreview || !effectivePreview.canSubmit) return;
    if (selectedRows.length === 0 || hasInvalidRow) return;
    if (isCashier) {
      const required = effectivePreview.approvalsRequired[0] ?? null;
      if (!required) {
        void executeCreate(null);
        return;
      }
      setPendingApproval(required);
      setApprovalOpen(true);
    } else {
      void executeCreate(null);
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
            Retur Barang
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

  if (!data) return null;

  const deadlineDisplay =
    isoToDisplayDate(data.returnDeadline) || data.returnDeadline;

  if (success) {
    const successItemRows = success.items.map((savedItem) => {
      const source = data.items.find(
        (item) => item.saleItemId === savedItem.saleItemId,
      );
      const name =
        "productName" in savedItem ? savedItem.productName : undefined;
      return {
        saleItemId: savedItem.saleItemId,
        productName: name ?? source?.productName ?? "Barang",
        quantity: savedItem.quantity,
        unitName: source?.unitName ?? "",
        condition: savedItem.condition,
        refundAmount: savedItem.refundAmount,
      };
    });
    return (
      <section
        className="mx-auto max-w-3xl space-y-5"
        aria-labelledby="sale-return-success-title"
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
                id="sale-return-success-title"
                role="status"
                className="text-xl font-semibold text-on-surface"
              >
                Retur Tersimpan
              </h1>
              <p className="font-mono text-sm font-semibold text-on-surface">
                {success.returnNumber}
              </p>
              <p className="text-sm text-on-surface">
                Total dikembalikan:{" "}
                <span className="font-semibold tabular-nums">
                  {formatRupiah(success.refundTotal)}
                </span>
              </p>
              <p className="text-sm text-on-surface-variant">
                {data.saleNumber} · {methodLabel(success.refundMethod)} ·{" "}
                {formatDateTimeWIB(success.returnedAt)}
              </p>
              <p className="text-sm text-on-surface-variant">
                Status: {success.isFullReturn ? "Retur penuh" : "Retur sebagian"}
              </p>
            </div>
          </div>
          <dl className="space-y-2 border-t border-outline-variant pt-3 text-sm">
            <div className="flex justify-between gap-3">
              <dt className="text-on-surface-variant">Pembulatan dikembalikan</dt>
              <dd className="tabular-nums">
                {formatRupiah(success.roundingRefunded)}
              </dd>
            </div>
            <div className="flex justify-between gap-3">
              <dt className="text-on-surface-variant">Mengurangi piutang</dt>
              <dd className="tabular-nums">
                {formatRupiah(success.creditReduction)}
              </dd>
            </div>
            <div className="flex justify-between gap-3 font-semibold">
              <dt>Dibayar ke pelanggan</dt>
              <dd className="tabular-nums">
                {formatRupiah(success.payoutAmount)}
              </dd>
            </div>
            {!isCashier &&
            success.lossAmount !== null &&
            isPositiveMoney(success.lossAmount) ? (
              <div className="flex justify-between gap-3 font-semibold text-error">
                <dt>Kerugian barang tidak layak</dt>
                <dd className="tabular-nums">
                  {formatRupiah(success.lossAmount)}
                </dd>
              </div>
            ) : null}
          </dl>
          <ul
            role="list"
            className="divide-y divide-outline-variant border-t border-outline-variant pt-1 text-sm"
          >
            {successItemRows.map((row) => (
              <li
                key={row.saleItemId}
                className="flex flex-wrap justify-between gap-2 py-2"
              >
                <span className="font-medium text-on-surface">
                  {row.productName} · {formatQuantity(row.quantity, row.unitName)}{" "}
                  · {conditionLabel(row.condition)}
                </span>
                <span className="tabular-nums">
                  {formatRupiah(row.refundAmount)}
                </span>
              </li>
            ))}
          </ul>
          <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
            <Link
              to={`/penjualan/${success.saleId}`}
              className="inline-flex min-h-11 items-center justify-center rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
            >
              Kembali ke Detail Penjualan
            </Link>
            <Link
              to={`/penjualan/retur/${success.returnId}`}
              className="inline-flex min-h-11 items-center justify-center rounded-sm bg-primary px-4 font-semibold text-on-primary"
            >
              Lihat Detail Retur
            </Link>
          </div>
        </Card>
      </section>
    );
  }

  return (
    <section
      className="mx-auto max-w-4xl space-y-5"
      aria-labelledby="sale-return-title"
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
          id="sale-return-title"
          className="text-2xl font-semibold text-on-surface"
        >
          Retur Barang – {data.saleNumber}
        </h1>
        <p className="mt-1 text-sm text-on-surface-variant">
          Tukar barang: lakukan retur lalu buat penjualan baru.
        </p>
      </div>

      <Card className="border-warning/40">
        <p className="text-sm text-on-surface">
          Retur diterima maksimal 5 hari sejak tanggal penjualan. Batas
          penjualan ini:{" "}
          <span className="font-semibold tabular-nums">{deadlineDisplay}</span>.
        </p>
      </Card>

      {!data.eligible ? (
        <Card className="space-y-3">
          <div role="alert" className="space-y-2">
            <p className="font-semibold text-on-surface">
              {data.reasonCode === "RET03"
                ? "Penjualan sudah dibatalkan, tidak dapat diretur."
                : data.reasonCode === "RET01"
                  ? "Retur melewati batas 5 hari kalender sejak tanggal penjualan."
                  : "Penjualan ini tidak dapat diretur."}
            </p>
            <Link
              to={`/penjualan/${saleId}`}
              className="inline-flex min-h-11 items-center rounded-sm bg-primary px-4 font-semibold text-on-primary"
            >
              Kembali ke Detail Penjualan
            </Link>
          </div>
        </Card>
      ) : (
        <form onSubmit={handleSubmit} className="space-y-5" noValidate>
          <Card className="space-y-4">
            <h2 className="text-lg font-semibold text-on-surface">
              1. Pilih Barang yang Diretur
            </h2>
            <ul role="list" className="divide-y divide-outline-variant">
              {rows.map((row) => (
                <li
                  key={row.item.saleItemId}
                  className="space-y-3 py-4 first:pt-0 last:pb-0"
                >
                  <div className="flex flex-wrap items-start justify-between gap-2">
                    <div className="min-w-0">
                      <h3 className="font-semibold text-on-surface">
                        {row.item.productName}
                      </h3>
                      <p className="text-xs text-on-surface-variant">
                        {row.item.sku} · Sudah diretur{" "}
                        {formatQuantity(row.item.returnedQuantity)} · Sisa bisa
                        diretur{" "}
                        {formatQuantity(
                          row.item.returnableQuantity,
                          row.item.unitName,
                        )}
                      </p>
                      <p className="mt-1 text-sm text-on-surface">
                        Harga transaksi asli:{" "}
                        <span className="tabular-nums">
                          {formatRupiah(row.item.unitPriceEffective)}
                        </span>{" "}
                        / {row.item.unitName}
                      </p>
                    </div>
                    {!row.item.eligible ? (
                      <StatusBadge kind="neutral">Tidak dapat diretur</StatusBadge>
                    ) : null}
                  </div>

                  {row.item.eligible ? (
                    <div className="grid gap-3 sm:grid-cols-2">
                      <TextField
                        label={`Jumlah retur ${row.item.productName}`}
                        inputMode="decimal"
                        autoComplete="off"
                        placeholder="0"
                        value={row.quantity}
                        onChange={(event) =>
                          updateDraft(row.item.saleItemId, {
                            quantity: event.currentTarget.value,
                          })
                        }
                        error={row.error ?? undefined}
                        helperText={`Maksimal ${formatQuantity(row.item.returnableQuantity, row.item.unitName)}`}
                        disabled={submitting}
                      />
                      <SelectField
                        label={`Kondisi ${row.item.productName}`}
                        value={row.condition}
                        onChange={(event) =>
                          updateDraft(row.item.saleItemId, {
                            condition: event.currentTarget
                              .value as SaleReturnCondition,
                          })
                        }
                        helperText={
                          isCashier
                            ? "Hanya Admin/Pemilik yang dapat menerima barang tidak layak."
                            : undefined
                        }
                        disabled={submitting}
                      >
                        <option value="SELLABLE">Layak jual</option>
                        <option value="UNSELLABLE" disabled={isCashier}>
                          Tidak layak jual (rusak)
                        </option>
                      </SelectField>
                    </div>
                  ) : (
                    <p className="text-sm text-on-surface-variant">
                      {row.item.reasonCode === "RET02"
                        ? "Sisa barang sudah diretur habis."
                        : "Barang ini tidak dapat diretur."}
                    </p>
                  )}
                </li>
              ))}
            </ul>
          </Card>

          <Card className="space-y-4">
            <h2 className="text-lg font-semibold text-on-surface">
              2. Alasan & Metode Pengembalian
            </h2>
            <SelectField
              label="Metode pengembalian"
              value={refundMethod}
              onChange={(event) => {
                setRefundMethod(event.currentTarget.value as SaleRefundMethod);
                setFormError(null);
                setFormErrorCode(null);
                setNeedsCash(false);
              }}
              disabled={submitting}
            >
              <option value="CASH">Tunai (dari laci)</option>
              <option value="TRANSFER">Transfer</option>
            </SelectField>
            <TextareaField
              label="Alasan retur"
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

          <Card className="space-y-3" aria-live="polite">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <h2 className="text-lg font-semibold text-on-surface">
                Pratinjau Retur
              </h2>
              {previewLoading ? (
                <span role="status" className="text-sm text-on-surface-variant">
                  Menghitung pratinjau...
                </span>
              ) : null}
            </div>

            {previewError ? (
              <div
                role="alert"
                className="space-y-2 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
              >
                <p>{previewError}</p>
                {previewErrorCode === "CSH03" ? (
                  <Link
                    to="/kas"
                    className="inline-flex min-h-11 items-center font-semibold underline"
                  >
                    Buka Kas
                  </Link>
                ) : (
                  <Button
                    variant="outlined"
                    onClick={() => setPreviewReloadTick((value) => value + 1)}
                  >
                    Coba lagi
                  </Button>
                )}
              </div>
            ) : null}

            {displayPreview ? (
              <dl className="space-y-2 text-sm">
                <div className="flex justify-between gap-3">
                  <dt className="text-on-surface-variant">
                    Nilai barang diretur
                  </dt>
                  <dd className="tabular-nums text-on-surface">
                    {formatRupiah(itemsRefundTotal)}
                  </dd>
                </div>
                <div className="flex flex-wrap justify-between gap-3">
                  <dt className="text-on-surface-variant">
                    Pembulatan dikembalikan
                  </dt>
                  <dd className="tabular-nums text-on-surface">
                    {formatRupiah(displayPreview.roundingRefunded)}
                    {displayPreview.isFullReturn
                      ? " · Retur penuh: pembulatan ikut dikembalikan."
                      : displayPreview.roundingRefunded === "0"
                        ? " (Retur sebagian)"
                        : ""}
                  </dd>
                </div>
                <div className="flex justify-between gap-3 font-semibold">
                  <dt className="text-on-surface">
                    Total dikembalikan ke pelanggan
                  </dt>
                  <dd className="tabular-nums text-on-surface">
                    {formatRupiah(displayPreview.refundTotal)}
                  </dd>
                </div>
                <div className="flex justify-between gap-3">
                  <dt className="text-on-surface-variant">
                    Mengurangi piutang pelanggan
                  </dt>
                  <dd className="tabular-nums text-on-surface">
                    {formatRupiah(displayPreview.creditReduction)}
                  </dd>
                </div>
                <div className="flex justify-between gap-3">
                  <dt className="text-on-surface-variant">
                    Dibayar ke pelanggan (
                    {methodLabel(displayPreview.refundMethod)})
                  </dt>
                  <dd className="tabular-nums text-on-surface">
                    {formatRupiah(displayPreview.payoutAmount)}
                  </dd>
                </div>
              </dl>
            ) : !previewError ? (
              <p className="text-sm text-on-surface-variant">
                Isi jumlah barang yang diretur untuk melihat pratinjau.
              </p>
            ) : null}

            {displayPreview && !effectivePreview && !previewLoading ? (
              <p className="text-xs text-on-surface-variant">
                Pratinjau terakhir ditampilkan; menunggu isi terbaru dihitung.
              </p>
            ) : null}

            {cashMessage ? (
              <div
                role="alert"
                className="flex flex-wrap items-center gap-3 rounded-sm border border-warning/40 bg-warning-container p-3 text-sm text-on-warning-container"
              >
                <span>{cashMessage}</span>
                {needsOpenCash ? (
                  <Link
                    to="/kas"
                    className="inline-flex min-h-11 items-center font-semibold underline"
                  >
                    Buka Kas
                  </Link>
                ) : null}
              </div>
            ) : null}

            {isCashier &&
            effectivePreview &&
            effectivePreview.approvalsRequired.length > 0 ? (
              <p className="text-sm text-on-surface-variant">
                Retur ini memerlukan persetujuan Pemilik/Admin sebelum disimpan.
              </p>
            ) : null}
          </Card>

          {formError ? (
            <div
              role="alert"
              className="space-y-2 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
            >
              <p>{formError}</p>
              {needsCash || formErrorCode === "CSH03" ? (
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

          <Button
            type="submit"
            className="w-full"
            disabled={!effectivePreview?.canSubmit || submitting}
            icon={
              isCashier ? (
                <ShieldCheck aria-hidden="true" size={17} />
              ) : undefined
            }
          >
            {submitting
              ? "Menyimpan..."
              : isCashier
                ? "Minta Persetujuan"
                : "Simpan Retur"}
          </Button>
        </form>
      )}

      {pendingApproval ? (
        <ApprovalModal
          open={approvalOpen}
          action={pendingApproval.action}
          subject={pendingApproval.subject}
          amount={pendingApproval.amount}
          title="Persetujuan Retur Barang"
          description="Minta Pemilik atau Admin memasukkan PIN 6 digit untuk menyetujui retur barang ini."
          summary={`Retur ${data.saleNumber} · ${formatRupiah(
            effectivePreview?.refundTotal ?? pendingApproval.amount,
          )}`}
          onApproved={(grant) => {
            setApprovalOpen(false);
            void executeCreate(grant.approvalId);
          }}
          onCancel={() => {
            setApprovalOpen(false);
            setPendingApproval(null);
          }}
        />
      ) : null}
    </section>
  );
}
