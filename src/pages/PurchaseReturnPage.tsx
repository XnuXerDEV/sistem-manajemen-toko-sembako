import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
} from "react";
import { Link, useParams } from "react-router-dom";
import { ArrowLeft } from "lucide-react";
import { useAuth } from "../auth/useAuth";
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
  type PurchaseReturnItemInput,
  type PurchaseReturnPreviewResult,
} from "../services/purchaseReturnService";
import { formatQuantity, formatRupiah } from "../utils/formatters";
import { usePayloadIdempotencyKey } from "../utils/idempotency";
import { parseQuantityInput } from "./saleReturnShared";
import { CashierSessionRequired } from "./ReceivablesPage";

const PREVIEW_DEBOUNCE_MS = 300;

type Step = "pilih" | "alasan" | "sukses";

function reasonLengthValid(value: string): boolean {
  const len = Array.from(value.trim()).length;
  return len >= 3 && len <= 500;
}

export function PurchaseReturnPage() {
  const { purchaseId = "" } = useParams();
  const { user } = useAuth();
  const isOwner = user?.role === "OWNER";
  const isAdmin = user?.role === "ADMIN";
  const canWrite = isOwner || isAdmin;

  if (!canWrite) {
    return <CashierSessionRequired />;
  }

  const [step, setStep] = useState<Step>("pilih");
  const [returnableItems, setReturnableItems] = useState<
    Awaited<ReturnType<typeof purchaseReturnableGet>>["items"]
  >([]);
  const [draftQuantities, setDraftQuantities] = useState<Map<string, string>>(
    new Map(),
  );
  const [reason, setReason] = useState("");
  const [preview, setPreview] = useState<PurchaseReturnPreviewResult | null>(
    null,
  );
  const [previewError, setPreviewError] = useState<string | null>(null);
  const [success, setSuccess] = useState<{
    returnNumber: string;
    totalValue: string;
    payableReduction: string;
    refundReceived: string;
  } | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const [saveError, setSaveError] = useState<string | null>(null);
  const [reload, setReload] = useState(0);

  const payKey = usePayloadIdempotencyKey();
  const previewTimer = useRef<ReturnType<typeof setTimeout> | null>(null);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void purchaseReturnableGet(purchaseId)
      .then((result) => {
        if (active) setReturnableItems(result.items);
      })
      .catch((err: unknown) => {
        if (active) {
          setError(
            err instanceof PurchaseReturnServiceError
              ? err.message
              : "Gagal memuat data barang yang dapat diretur.",
          );
        }
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [purchaseId, reload]);

  const itemsWithDraft = useMemo(
    () =>
      returnableItems.map((item) => ({
        ...item,
        draftQuantity: draftQuantities.get(item.purchaseItemId) ?? "",
      })),
    [returnableItems, draftQuantities],
  );

  const selectedItems = useMemo(
    () =>
      itemsWithDraft.filter((item) => {
        const parsed = parseQuantityInput(item.draftQuantity);
        return parsed.valid && BigInt(parsed.text) > 0n;
      }),
    [itemsWithDraft],
  );

  const hasAnySelection = selectedItems.length > 0;

  const requestPreview = useCallback(() => {
    if (!hasAnySelection) {
      setPreview(null);
      setPreviewError(null);
      return;
    }
    const input: PurchaseReturnItemInput[] = selectedItems.map((item) => ({
      purchaseItemId: item.purchaseItemId,
      quantity: item.draftQuantity,
    }));
    void purchaseReturnPreview(purchaseId, input)
      .then((result) => {
        setPreview(result);
        setPreviewError(null);
      })
      .catch((err: unknown) => {
        setPreview(null);
        setPreviewError(
          err instanceof PurchaseReturnServiceError
            ? err.message
            : "Gagal membuat pratinjau retur.",
        );
      });
  }, [purchaseId, hasAnySelection, selectedItems]);

  useEffect(() => {
    if (previewTimer.current) window.clearTimeout(previewTimer.current);
    previewTimer.current = window.setTimeout(requestPreview, PREVIEW_DEBOUNCE_MS);
    return () => {
      if (previewTimer.current) window.clearTimeout(previewTimer.current);
    };
  }, [requestPreview]);

  const handleQuantityChange = (purchaseItemId: string, value: string) => {
    setDraftQuantities((prev) => {
      const next = new Map(prev);
      if (value === "") next.delete(purchaseItemId);
      else next.set(purchaseItemId, value);
      return next;
    });
  };

  const isPreviewStale = useMemo(() => {
    if (!preview) return false;
    const previewItemIds = new Set(preview.items.map((i) => i.purchaseItemId));
    const selectedItemIds = new Set(selectedItems.map((i) => i.purchaseItemId));
    if (previewItemIds.size !== selectedItemIds.size) return true;
    for (const id of selectedItemIds) {
      if (!previewItemIds.has(id)) return true;
    }
    return false;
  }, [preview, selectedItems]);

  const canSave =
    step === "alasan" &&
    !!preview &&
    !isPreviewStale &&
    reasonLengthValid(reason) &&
    !saving;

  const handleSave = async () => {
    if (!canSave || !preview) return;
    setSaveError(null);
    setSaving(true);
    try {
      const input: PurchaseReturnItemInput[] = selectedItems.map((item) => ({
        purchaseItemId: item.purchaseItemId,
        quantity: item.draftQuantity,
      }));
      const result = await purchaseReturnCreate({
        purchaseId,
        items: input,
        reason: reason.trim(),
        idempotencyKey: payKey.get({
          purchaseId,
          items: input,
          reason: reason.trim(),
        }),
      });
      payKey.reset();
      setSaving(false);
      setSuccess({
        returnNumber: result.returnNumber,
        totalValue: result.totalValue,
        payableReduction: result.payableReduction,
        refundReceived: result.refundReceived,
      });
      setStep("sukses");
      setReload((c) => c + 1);
    } catch (err: unknown) {
      setSaving(false);
      setSaveError(
        err instanceof PurchaseReturnServiceError
          ? err.message
          : "Gagal mencatat retur supplier.",
      );
    }
  };

  if (loading) {
    return (
      <section className="mx-auto max-w-5xl space-y-3" role="status" aria-label="Memuat halaman retur ke supplier">
        <Skeleton className="h-10 w-64" />
        <Skeleton className="h-32 w-full" />
        <Skeleton className="h-48 w-full" />
      </section>
    );
  }

  if (error) {
    return (
      <section className="mx-auto max-w-5xl">
        <ErrorState
          description={error}
          onRetry={() => setReload((c) => c + 1)}
        />
      </section>
    );
  }

  const returnSummary = (
    <>
      {preview ? (
        <div className="p-md rounded-md bg-surface-container-low border border-outline-variant flex flex-col gap-xs">
          <div className="flex justify-between">
            <span>Nilai retur</span>
            <span className="font-semibold">
              {formatRupiah(preview.totalValue)}
            </span>
          </div>
          <div className="flex justify-between">
            <span>Mengurangi utang ke supplier</span>
            <span className="font-semibold">
              {formatRupiah(preview.payableReduction)}
            </span>
          </div>
          <div className="flex justify-between text-primary font-semibold">
            <span>Uang kembali dari supplier (transfer)</span>
            <span className="font-semibold">
              {formatRupiah(preview.refundReceived)}
            </span>
          </div>
          <p className="font-label text-label-sm text-on-surface-variant pt-xs border-t border-outline-variant">
            Dicatat saja, tidak menyentuh laci kas. Terima uangnya lewat
            rekening.
          </p>
        </div>
      ) : null}
      {previewError ? (
        <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
          {previewError}
        </p>
      ) : null}
    </>
  );

  if (step === "sukses") {
    return (
      <section className="mx-auto max-w-5xl space-y-5" aria-labelledby="purchase-return-success-title">
        <Link
          to="/pembelian"
          className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
        >
          <ArrowLeft aria-hidden="true" size={17} />
          Kembali ke daftar pembelian
        </Link>

        <div className="flex flex-wrap items-start justify-between gap-3">
          <div>
            <h1 id="purchase-return-success-title" className="font-mono text-2xl font-semibold text-on-surface">
              Retur Supplier Tersimpan
            </h1>
            {success ? (
              <p className="mt-1 font-mono text-sm font-semibold text-on-surface">
                {success.returnNumber}
              </p>
            ) : null}
          </div>
          <StatusBadge kind="success">Selesai</StatusBadge>
        </div>

        {success ? (
          <Card className="p-lg rounded-md bg-success-container text-on-success-container space-y-2">
            <p className="font-body text-body-md">
              Nilai retur{" "}
              <span className="font-semibold">{formatRupiah(
                success.totalValue,
              )}</span>{" "}
              · Utang berkurang{" "}
              <span className="font-semibold">{formatRupiah(
                success.payableReduction,
              )}</span>{" "}
              · Uang kembali transfer{" "}
              <span className="font-semibold">{formatRupiah(
                success.refundReceived,
              )}</span>.
            </p>
            <p className="font-label text-label-sm text-on-success-container">
              Dicatat saja, tidak menyentuh laci kas. Terima uangnya lewat
              rekening.
            </p>
          </Card>
        ) : null}

        <div className="flex gap-3">
          <Link
            to={`/pembelian/${purchaseId}`}
            className="inline-flex min-h-11 items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
          >
            <ArrowLeft aria-hidden="true" size={17} />
            Kembali ke Detail Pembelian
          </Link>
          <Link
            to="/pembelian"
            className="inline-flex min-h-11 items-center justify-center gap-2 rounded-sm bg-primary px-4 font-semibold text-on-primary hover:bg-primary/90"
          >
            Daftar Pembelian
          </Link>
        </div>
      </section>
    );
  }

  return (
    <section className="mx-auto max-w-5xl space-y-5" aria-labelledby="purchase-return-title">
      <Link
        to={`/pembelian/${purchaseId}`}
        className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
      >
        <ArrowLeft aria-hidden="true" size={17} />
        Kembali ke Detail Pembelian
      </Link>

      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h1 id="purchase-return-title" className="font-mono text-2xl font-semibold text-on-surface">
            Retur ke Supplier
          </h1>
          <p className="mt-1 text-sm text-on-surface-variant">
            Retur untuk pembelian #{purchaseId.slice(0, 8)}
          </p>
        </div>
      </div>

      <div className="rounded-md bg-secondary-container p-md text-on-secondary-container flex items-center gap-sm">
        <span className="material-symbols-outlined text-[20px]" aria-hidden="true">
          info
        </span>
        <p className="font-body text-body-md">
          Barang diambil dari batch pembelian ini. Bila sebagian sudah terjual
          atau dipindah, hanya yang masih ada yang bisa diretur.
        </p>
      </div>

      {saveError ? (
        <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
          {saveError}
        </p>
      ) : null}

      {step === "pilih" ? (
        <>
          <section className="p-lg rounded-md bg-surface-container-lowest border border-outline-variant flex flex-col gap-md">
            <h2 className="font-title text-title-lg">Langkah 1 — Pilih Barang</h2>
            <div className="overflow-x-auto">
              <table className="w-full text-left border-collapse">
                <thead>
                  <tr className="border-b border-outline-variant bg-surface-container-low text-label-md font-label text-on-surface-variant">
                    <th className="py-md px-sm">Produk &amp; Satuan Beli</th>
                    <th className="py-md px-sm text-right">Dibeli &amp; Sisa Retur</th>
                    <th className="py-md px-sm text-right">Stok Batch</th>
                    <th className="py-md px-sm text-right">Harga Beli</th>
                    <th className="py-md px-sm text-right">Jumlah Retur</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-outline-variant text-body-md">
                  {itemsWithDraft.length === 0 ? (
                    <tr>
                      <td colSpan={5} className="py-md px-sm text-center text-on-surface-variant">
                        Tidak ada barang yang dapat diretur.
                      </td>
                    </tr>
                  ) : (
                    itemsWithDraft.map((item) => (
                      <tr
                        key={item.purchaseItemId}
                        className="hover:bg-surface-container-low"
                      >
                        <td className="py-md px-sm align-top">
                          <p className="font-medium">{item.productName}</p>
                          <p className="font-mono text-mono-sm text-on-surface-variant">
                            Batch {item.batchCode}
                          </p>
                        </td>
                        <td className="py-md px-sm text-right align-top">
                          <p>
                            {formatQuantity(item.quantityBeli, item.unitCode)}
                          </p>
                          <p className="font-label text-label-sm text-on-surface-variant">
                            sudah diretur {formatQuantity(
                              item.quantityReturned,
                              item.unitCode,
                            )} · sisa bisa diretur{" "}
                            {formatQuantity(
                              item.quantityReturnable,
                              item.unitCode,
                            )}
                          </p>
                        </td>
                        <td className="py-md px-sm text-right align-top">
                          stok batch tersedia{" "}
                          {formatQuantity(item.baseQuantity, item.unitCode)}
                        </td>
                        <td className="py-md px-sm text-right align-top">
                          {formatRupiah(item.unitPrice)}
                        </td>
                        <td className="py-md px-sm text-right align-top">
                          <TextField
                            label="Jumlah retur"
                            value={item.draftQuantity}
                            onChange={(event) =>
                              handleQuantityChange(
                                item.purchaseItemId,
                                event.target.value,
                              )
                            }
                            inputMode="text"
                            className="w-24 text-right"
                            placeholder="0"
                          />
                          {item.draftQuantity !== "" &&
                          !parseQuantityInput(item.draftQuantity).valid ? (
                            <p className="text-xs text-on-error mt-1">
                              Kuantitas tidak valid
                            </p>
                          ) : null}
                        </td>
                      </tr>
                    ))
                  )}
                </tbody>
              </table>
            </div>
          </section>

          <div className="grid grid-cols-1 lg:grid-cols-2 gap-lg">
            <section className="p-lg rounded-md bg-surface-container-lowest border border-outline-variant flex flex-col gap-md">
              <h2 className="font-title text-title-lg">
                Langkah 2 — Alasan dan Penyelesaian
              </h2>
              <div>
                <label className="font-label text-label-md">
                  Alasan retur ke supplier (wajib, min 3 karakter)
                </label>
                <TextareaField
                  label="Alasan retur ke supplier"
                  value={reason}
                  rows={2}
                  onChange={(event) => setReason(event.target.value)}
                  className="w-full"
                />
                {!reasonLengthValid(reason) ? (
                  <p className="text-xs text-on-error mt-1">
                    Alasan wajib diisi minimal 3 karakter dan maksimal 500
                    karakter.
                  </p>
                ) : null}
              </div>
              {returnSummary}
              <Button
                disabled={
                  !hasAnySelection || !preview || isPreviewStale || saving
                }
                onClick={() => {
                  if (!reasonLengthValid(reason)) return;
                  setStep("alasan");
                }}
              >
                Lanjut ke Alasan
              </Button>
            </section>

            <section className="flex flex-col gap-md">
              <div className="p-lg rounded-md bg-surface-container-lowest border border-outline-variant flex flex-col gap-xs">
                <h2 className="font-title text-title-md">
                  Validasi yang Diterapkan
                </h2>
                <ul className="list-disc pl-lg font-body text-body-md text-on-surface-variant space-y-xs">
                  <li>Pembelian tidak ditemukan.</li>
                  <li>
                    Baris pembelian tidak ditemukan atau bukan milik pembelian
                    ini.
                  </li>
                  <li>
                    Kuantitas retur melebihi sisa yang dapat diretur.
                  </li>
                  <li>
                    Stok batch tidak mencukupi untuk kuantitas retur.
                  </li>
                  <li>Alasan retur wajib diisi minimal 3 karakter.</li>
                </ul>
              </div>
            </section>
          </div>
        </>
      ) : (
        <>
          <section className="p-lg rounded-md bg-surface-container-lowest border border-outline-variant flex flex-col gap-md">
            <h2 className="font-title text-title-lg">
              Langkah 2 — Alasan dan Penyelesaian
            </h2>
            <div>
              <label className="font-label text-label-md">
                Alasan retur ke supplier (wajib, min 3 karakter)
              </label>
              <TextareaField
                label="Alasan retur ke supplier"
                value={reason}
                rows={2}
                onChange={(event) => setReason(event.target.value)}
                className="w-full"
              />
              {!reasonLengthValid(reason) ? (
                <p className="text-xs text-on-error mt-1">
                  Alasan wajib diisi minimal 3 karakter dan maksimal 500
                  karakter.
                </p>
              ) : null}
            </div>
            {returnSummary}
            <div className="flex justify-end gap-3">
              <Button
                variant="outlined"
                onClick={() => setStep("pilih")}
                disabled={saving}
              >
                Kembali ke Pilihan Barang
              </Button>
              <Button disabled={!canSave} onClick={handleSave}>
                {saving ? "Menyimpan..." : "Simpan Retur Supplier"}
              </Button>
            </div>
          </section>
        </>
      )}
    </section>
  );
}
