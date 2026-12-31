import {
  useEffect,
  useMemo,
  useRef,
  useState,
  type FormEvent,
} from "react";
import { Link, useNavigate, useParams } from "react-router-dom";
import { ArrowLeft, CheckCircle2, Info, Package } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { AccessDenied } from "../components/ui/AccessDenied";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { ErrorState } from "../components/ui/ErrorState";
import { TextareaField, TextField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  PurchaseReturnServiceError,
  purchaseReturnCreate,
  purchaseReturnPreview,
  purchaseReturnableGet,
  type PurchaseReturnCreateResult,
  type PurchaseReturnItemInput,
  type PurchaseReturnPreviewResult,
  type PurchaseReturnableResult,
} from "../services/purchaseReturnService";
import {
  formatDateTimeWIB,
  formatQuantity,
  formatRupiah,
} from "../utils/formatters";
import { usePayloadIdempotencyKey } from "../utils/idempotency";
import {
  REASON_ERROR,
  compareDecimal,
  errorMessage,
  parseQuantityInput,
  reasonLength,
} from "./saleReturnShared";

const PREVIEW_DEBOUNCE_MS = 300;

/**
 * Pembuatan retur supplier hanya ADMIN. OWNER tetap dapat membaca daftar dan
 * detail retur; kasir ditolak. Server menegakkan aturan yang sama lewat
 * `fn_stock_authorize(..., 'ADMIN', ...)`.
 */
export function PurchaseReturnPage() {
  const { user } = useAuth();
  const navigate = useNavigate();

  if (user?.role !== "ADMIN") {
    return (
      <AccessDenied
        description="Hanya Admin yang dapat membuat retur supplier."
        onBack={() => navigate("/pembelian/retur")}
      />
    );
  }

  return <PurchaseReturnContent />;
}

function PurchaseReturnContent() {
  const { purchaseId = "" } = useParams();
  const navigate = useNavigate();

  const [returnable, setReturnable] = useState<PurchaseReturnableResult | null>(
    null,
  );
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [loadErrorCode, setLoadErrorCode] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

  const [draftQuantities, setDraftQuantities] = useState<
    Record<string, string>
  >({});
  const [reason, setReason] = useState("");
  const [reasonTouched, setReasonTouched] = useState(false);

  const [previewState, setPreviewState] = useState<{
    signature: string;
    result: PurchaseReturnPreviewResult;
  } | null>(null);
  const [lastPreview, setLastPreview] =
    useState<PurchaseReturnPreviewResult | null>(null);
  const [previewLoading, setPreviewLoading] = useState(false);
  const [previewError, setPreviewError] = useState<string | null>(null);
  const [previewReloadTick, setPreviewReloadTick] = useState(0);
  const previewSeqRef = useRef(0);

  const [saving, setSaving] = useState(false);
  const [saveError, setSaveError] = useState<string | null>(null);
  const [success, setSuccess] = useState<PurchaseReturnCreateResult | null>(
    null,
  );

  const payKey = usePayloadIdempotencyKey();

  useEffect(() => {
    let active = true;
    if (purchaseId.trim() === "") {
      setLoading(false);
      setReturnable(null);
      setLoadError("ID pembelian tidak valid.");
      setLoadErrorCode(null);
      return;
    }
    setLoading(true);
    setLoadError(null);
    setLoadErrorCode(null);
    void purchaseReturnableGet(purchaseId)
      .then((result) => {
        if (!active) return;
        setReturnable(result);
        setDraftQuantities({});
      })
      .catch((cause: unknown) => {
        if (!active) return;
        setReturnable(null);
        setLoadError(
          errorMessage(cause, "Gagal memuat data barang yang dapat diretur."),
        );
        setLoadErrorCode(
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
  }, [purchaseId, reloadTick]);

  const rows = useMemo(() => {
    if (!returnable) return [];
    return returnable.items.map((item) => {
      const raw = draftQuantities[item.purchaseItemId] ?? "";
      const parsed = parseQuantityInput(raw);
      let error: string | null = null;
      if (raw.trim() !== "") {
        if (!parsed.valid) {
          error = "Kuantitas harus angka positif maksimal 3 desimal.";
        } else if (compareDecimal(parsed.text, item.quantityReturnable) > 0) {
          error = `Kuantitas retur melebihi sisa yang dapat diretur (${formatQuantity(
            item.quantityReturnable,
            item.unitName || item.unitCode,
          )}).`;
        }
      }
      const selected = raw.trim() !== "" && parsed.valid && error === null;
      return { item, raw, parsed, error, selected };
    });
  }, [returnable, draftQuantities]);

  const hasInvalidRow = rows.some((row) => row.error !== null);
  const selectedRows = rows.filter((row) => row.selected);
  const selectionKey = rows
    .map((row) =>
      row.selected
        ? `${row.item.purchaseItemId}|${row.parsed.text}`
        : `${row.item.purchaseItemId}|-`,
    )
    .join(",");
  const previewItems = useMemo<PurchaseReturnItemInput[]>(
    () =>
      rows
        .filter((row) => row.selected)
        .map((row) => ({
          purchaseItemId: row.item.purchaseItemId,
          quantity: row.parsed.text,
        })),
    // selectionKey merangkum seluruh isi baris terpilih.
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [selectionKey],
  );
  const canPreview = selectedRows.length > 0 && !hasInvalidRow;
  const previewSignature = `${purchaseId}|${selectionKey}`;

  useEffect(() => {
    let cancelled = false;
    if (!canPreview) {
      previewSeqRef.current += 1;
      setPreviewState(null);
      setLastPreview(null);
      setPreviewLoading(false);
      setPreviewError(null);
      return;
    }
    setPreviewLoading(true);
    setPreviewError(null);
    const timer = window.setTimeout(() => {
      const sequence = ++previewSeqRef.current;
      void purchaseReturnPreview(purchaseId, previewItems)
        .then((result) => {
          if (cancelled || sequence !== previewSeqRef.current) return;
          setPreviewState({ signature: previewSignature, result });
          setLastPreview(result);
        })
        .catch((cause: unknown) => {
          if (cancelled || sequence !== previewSeqRef.current) return;
          setPreviewState(null);
          setPreviewError(
            errorMessage(cause, "Gagal membuat pratinjau retur supplier."),
          );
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
  }, [previewSignature, canPreview, previewReloadTick]);

  const effectivePreview =
    previewState && previewState.signature === previewSignature
      ? previewState.result
      : null;
  const displayPreview =
    effectivePreview ?? (previewError ? null : lastPreview);

  const reasonLen = reasonLength(reason);
  const reasonError =
    reasonTouched && (reasonLen < 3 || reasonLen > 500) ? REASON_ERROR : null;
  const canSave =
    !!effectivePreview &&
    !previewLoading &&
    selectedRows.length > 0 &&
    !hasInvalidRow &&
    reasonLen >= 3 &&
    reasonLen <= 500 &&
    !saving;

  const handleQuantityChange = (purchaseItemId: string, value: string) => {
    setDraftQuantities((current) => ({
      ...current,
      [purchaseItemId]: value,
    }));
    setSaveError(null);
  };

  const handleSubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setSaveError(null);
    if (reasonLen < 3 || reasonLen > 500) {
      setReasonTouched(true);
      setSaveError(REASON_ERROR);
      return;
    }
    if (!effectivePreview || !canSave) return;

    const input: PurchaseReturnItemInput[] = previewItems.map((item) => ({
      ...item,
    }));
    const trimmedReason = reason.trim();
    setSaving(true);
    try {
      const result = await purchaseReturnCreate({
        purchaseId,
        items: input,
        reason: trimmedReason,
        idempotencyKey: payKey.get({
          purchaseId,
          items: input,
          reason: trimmedReason,
        }),
      });
      payKey.reset();
      setSuccess(result);
    } catch (cause: unknown) {
      setSaveError(
        errorMessage(cause, "Gagal mencatat retur supplier."),
      );
    } finally {
      setSaving(false);
    }
  };

  if (loading) {
    return (
      <section
        className="mx-auto max-w-5xl space-y-3"
        role="status"
        aria-label="Memuat halaman retur ke supplier"
      >
        <Skeleton className="h-10 w-64" />
        <Skeleton className="h-32 w-full" />
        <Skeleton className="h-48 w-full" />
      </section>
    );
  }

  if (loadError) {
    if (loadErrorCode === "AUTH2") {
      return (
        <AccessDenied
          description={loadError}
          onBack={() => navigate("/pembelian/retur")}
        />
      );
    }
    return (
      <section className="mx-auto max-w-5xl">
        <ErrorState
          description={loadError}
          onRetry={() => setReloadTick((value) => value + 1)}
          retryLabel="Coba lagi"
        />
      </section>
    );
  }

  if (!returnable) return null;

  if (success) {
    return (
      <section
        className="mx-auto max-w-3xl space-y-5"
        aria-labelledby="purchase-return-success-title"
      >
        <Card className="space-y-4 border-success/40">
          <div className="flex items-start gap-3">
            <CheckCircle2
              aria-hidden="true"
              className="mt-0.5 shrink-0 text-success"
              size={22}
            />
            <div className="min-w-0 flex-1 space-y-1">
              <h1
                id="purchase-return-success-title"
                role="status"
                className="text-xl font-semibold text-on-surface"
              >
                Retur Supplier Tersimpan
              </h1>
              <p className="font-mono text-sm font-semibold text-on-surface">
                {success.returnNumber}
              </p>
              <p className="text-sm text-on-surface-variant">
                {success.docNumber} · {formatDateTimeWIB(success.returnedAt)}
              </p>
              <StatusBadge kind={success.isFullReturn ? "success" : "neutral"}>
                {success.isFullReturn ? "Retur Penuh" : "Retur Sebagian"}
              </StatusBadge>
            </div>
          </div>
          <dl className="space-y-2 border-t border-outline-variant pt-3 text-sm">
            <div className="flex justify-between gap-3">
              <dt className="text-on-surface-variant">Nilai retur</dt>
              <dd className="font-semibold tabular-nums">
                {formatRupiah(success.totalValue)}
              </dd>
            </div>
            <div className="flex justify-between gap-3">
              <dt className="text-on-surface-variant">
                Mengurangi utang ke supplier
              </dt>
              <dd className="tabular-nums">
                {formatRupiah(success.payableReduction)}
              </dd>
            </div>
            <div className="flex justify-between gap-3 font-semibold text-primary">
              <dt>Uang kembali transfer</dt>
              <dd className="tabular-nums">
                {formatRupiah(success.refundReceived)}
              </dd>
            </div>
          </dl>
          <p className="text-xs text-on-surface-variant">
            Dicatat saja, tidak menyentuh laci kas. Terima uangnya lewat
            rekening.
          </p>
          <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
            <Link
              to={`/pembelian/${success.purchaseId}`}
              className="inline-flex min-h-11 items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
            >
              <ArrowLeft aria-hidden="true" size={17} />
              Kembali ke Detail Pembelian
            </Link>
            <Link
              to={`/pembelian/retur/${success.returnId}`}
              className="inline-flex min-h-11 items-center justify-center rounded-sm bg-primary px-4 font-semibold text-on-primary hover:bg-primary/90"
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
      className="mx-auto max-w-5xl space-y-5"
      aria-labelledby="purchase-return-title"
    >
      <div>
        <Link
          to={`/pembelian/${purchaseId}`}
          className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
        >
          <ArrowLeft aria-hidden="true" size={17} />
          Kembali ke Detail Pembelian
        </Link>
      </div>

      <div>
        <h1
          id="purchase-return-title"
          className="text-2xl font-semibold text-on-surface"
        >
          Retur ke Supplier
        </h1>
        <p className="mt-1 text-sm text-on-surface-variant">
          Pembelian{" "}
          <span className="font-mono text-xs font-semibold text-on-surface">
            {returnable.docNumber}
          </span>
          {returnable.supplierName ? ` · ${returnable.supplierName}` : ""}
        </p>
      </div>

      <div className="flex items-start gap-3 rounded-md bg-secondary-container p-md text-on-secondary-container">
        <Info aria-hidden="true" className="mt-0.5 shrink-0" size={20} />
        <p className="text-sm leading-6">
          Barang diambil dari batch pembelian ini. Bila sebagian sudah terjual
          atau dipindah, hanya yang masih ada yang bisa diretur. Penggantian
          barang dicatat sebagai pembelian baru.
        </p>
      </div>

      <form onSubmit={handleSubmit} className="space-y-5" noValidate>
        <Card className="space-y-4">
          <div className="flex items-center gap-2">
            <Package
              aria-hidden="true"
              className="text-primary"
              size={20}
            />
            <h2 className="text-lg font-semibold text-on-surface">
              Pilih Barang yang Diretur
            </h2>
          </div>

          <div className="overflow-hidden rounded-md border border-outline-variant">
            <table className="block w-full border-collapse text-left text-sm md:table">
              <thead className="hidden bg-surface-container-low text-xs text-on-surface-variant md:table-header-group">
                <tr>
                  <th
                    scope="col"
                    className="border-b border-outline-variant px-3 py-3 font-medium"
                  >
                    Produk &amp; Satuan Beli
                  </th>
                  <th
                    scope="col"
                    className="border-b border-l border-outline-variant px-3 py-3 text-right font-medium"
                  >
                    Dibeli &amp; Sisa Retur
                  </th>
                  <th
                    scope="col"
                    className="border-b border-l border-outline-variant px-3 py-3 text-right font-medium"
                  >
                    Stok Batch
                  </th>
                  <th
                    scope="col"
                    className="border-b border-l border-outline-variant px-3 py-3 text-right font-medium"
                  >
                    Harga Beli
                  </th>
                  <th
                    scope="col"
                    className="w-44 border-b border-l border-outline-variant px-3 py-3 text-right font-medium"
                  >
                    Jumlah Retur
                  </th>
                </tr>
              </thead>
              <tbody className="block md:table-row-group">
                {rows.length === 0 ? (
                  <tr className="block md:table-row">
                    <td
                      colSpan={5}
                      className="block px-4 py-6 text-center text-on-surface-variant md:table-cell"
                    >
                      Tidak ada barang yang dapat diretur.
                    </td>
                  </tr>
                ) : (
                  rows.map((row) => (
                    <tr
                      key={row.item.purchaseItemId}
                      className="block border-b border-outline-variant last:border-b-0 md:table-row md:hover:bg-surface-container-low"
                    >
                      <td className="block px-4 py-3 align-top md:table-cell md:border-r md:border-outline-variant">
                        <p className="mb-1 text-xs font-medium text-on-surface-variant md:hidden">
                          Produk
                        </p>
                        <p className="font-medium text-on-surface">
                          {row.item.productName}
                        </p>
                        <p className="mt-1 font-mono text-xs text-on-surface-variant">
                          SKU {row.item.sku} · Batch {row.item.batchCode}
                        </p>
                        <p className="mt-1 text-xs text-on-surface-variant">
                          {row.item.unitName} ({row.item.unitCode})
                        </p>
                      </td>
                      <td className="block px-4 py-3 align-top md:table-cell md:border-r md:border-outline-variant md:text-right">
                        <p className="mb-1 text-xs font-medium text-on-surface-variant md:hidden">
                          Dibeli &amp; sisa retur
                        </p>
                        <p className="tabular-nums">
                          {formatQuantity(
                            row.item.quantityBeli,
                            row.item.unitCode,
                          )}
                        </p>
                        <p className="mt-1 text-xs text-on-surface-variant">
                          {`sudah diretur ${formatQuantity(
                            row.item.quantityReturned,
                            row.item.unitCode,
                          )} · sisa bisa diretur ${formatQuantity(
                            row.item.quantityReturnable,
                            row.item.unitCode,
                          )}`}
                        </p>
                      </td>
                      <td className="block px-4 py-3 align-top md:table-cell md:border-r md:border-outline-variant md:text-right">
                        <p className="mb-1 text-xs font-medium text-on-surface-variant md:hidden">
                          Stok batch
                        </p>
                        <p className="text-on-surface-variant">
                          {`stok batch tersedia ${formatQuantity(
                            row.item.baseQuantity,
                            row.item.unitCode,
                          )}`}
                        </p>
                      </td>
                      <td className="block px-4 py-3 align-top tabular-nums md:table-cell md:border-r md:border-outline-variant md:text-right">
                        <p className="mb-1 text-xs font-medium text-on-surface-variant md:hidden">
                          Harga beli
                        </p>
                        {formatRupiah(row.item.unitPrice)}
                      </td>
                      <td className="block px-4 py-3 align-top md:table-cell md:text-right">
                        <TextField
                          label="Jumlah retur"
                          value={row.raw}
                          onChange={(event) =>
                            handleQuantityChange(
                              row.item.purchaseItemId,
                              event.target.value,
                            )
                          }
                          inputMode="decimal"
                          autoComplete="off"
                          placeholder="0"
                          disabled={saving}
                          error={row.error ?? undefined}
                          className="w-full md:w-40"
                        />
                      </td>
                    </tr>
                  ))
                )}
              </tbody>
            </table>
          </div>
        </Card>

        <div className="grid gap-5 lg:grid-cols-2">
          <Card className="space-y-4">
            <h2 className="text-lg font-semibold text-on-surface">
              Alasan &amp; Penyelesaian
            </h2>
            <TextareaField
              label="Alasan retur ke supplier"
              value={reason}
              rows={3}
              onChange={(event) => {
                setReason(event.target.value);
                setSaveError(null);
              }}
              onBlur={() => setReasonTouched(true)}
              helperText="Wajib diisi, minimal 3 karakter dan maksimal 500 karakter."
              error={reasonError ?? undefined}
              disabled={saving}
            />
          </Card>

          <Card className="space-y-4" aria-live="polite">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <h2 className="text-lg font-semibold text-on-surface">
                Ringkasan Retur
              </h2>
              {previewLoading ? (
                <span
                  role="status"
                  className="text-sm text-on-surface-variant"
                >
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
                <Button
                  variant="outlined"
                  onClick={() => setPreviewReloadTick((value) => value + 1)}
                >
                  Coba hitung ulang
                </Button>
              </div>
            ) : null}

            {displayPreview ? (
              <div className="space-y-2 rounded-md border border-outline-variant bg-surface-container-low p-md text-sm">
                <div className="flex justify-between gap-3">
                  <span className="text-on-surface-variant">Nilai retur</span>
                  <span className="font-semibold tabular-nums text-on-surface">
                    {formatRupiah(displayPreview.totalValue)}
                  </span>
                </div>
                <div className="flex justify-between gap-3">
                  <span className="text-on-surface-variant">
                    Mengurangi utang ke supplier
                  </span>
                  <span className="tabular-nums text-on-surface">
                    {formatRupiah(displayPreview.payableReduction)}
                  </span>
                </div>
                <div className="flex justify-between gap-3 font-semibold text-primary">
                  <span>Uang kembali dari supplier (transfer)</span>
                  <span className="tabular-nums">
                    {formatRupiah(displayPreview.refundReceived)}
                  </span>
                </div>
                <p className="border-t border-outline-variant pt-2 text-xs text-on-surface-variant">
                  Dicatat saja, tidak menyentuh laci kas. Terima uangnya lewat
                  rekening.
                </p>
              </div>
            ) : !previewError && !previewLoading ? (
              <p className="text-sm text-on-surface-variant">
                Isi jumlah barang yang akan diretur untuk melihat pratinjau.
              </p>
            ) : null}

            {displayPreview && !effectivePreview && !previewLoading ? (
              <p className="text-xs text-on-surface-variant">
                Pratinjau terakhir ditampilkan; menunggu isi terbaru dihitung.
              </p>
            ) : null}
          </Card>
        </div>

        {saveError ? (
          <p
            role="alert"
            className="rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
          >
            {saveError}
          </p>
        ) : null}

        <Button
          type="submit"
          className="w-full"
          disabled={!canSave}
        >
          {saving ? "Menyimpan..." : "Simpan Retur Supplier"}
        </Button>
      </form>
    </section>
  );
}
