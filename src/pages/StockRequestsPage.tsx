import { useEffect, useState } from "react";
import { Link } from "react-router-dom";
import { Check, Send, X } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Modal } from "../components/ui/Modal";
import { SelectField, TextField, TextareaField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import { usePayloadIdempotencyKey } from "../utils/idempotency";
import {
  createStockTransferRequest,
  listStockSummary,
  listStockTransferRequests,
  rejectStockTransferRequest,
  StockServiceError,
  type StockSummaryItem,
  type StockTransferRequestListItem,
  type StockTransferRequestStatusFilter,
} from "../services/stockService";
import { formatDateTimeWIB, formatQuantity } from "../utils/formatters";

const PAGE_SIZE = 50;

function message(error: unknown, fallback: string): string {
  if (error instanceof StockServiceError) {
    return error.message;
  }
  return fallback;
}

function statusBadge(status: string) {
  if (status === "PENDING") return <StatusBadge kind="warning">Menunggu</StatusBadge>;
  if (status === "APPROVED") return <StatusBadge kind="success">Disetujui</StatusBadge>;
  if (status === "REJECTED") return <StatusBadge kind="error">Ditolak</StatusBadge>;
  return <StatusBadge kind="neutral">{status}</StatusBadge>;
}

export function StockRequestsPage() {
  const { user } = useAuth();
  const role = user?.role;
  const isCashier = role === "CASHIER";
  const isAdmin = role === "ADMIN";
  const canManage = isAdmin;

  // --- Kasir: formulir pengajuan ---
  // Saran produk untuk kasir diambil dari stock_summary_list (semua peran,
  // hanya produk aktif, tanpa nilai/HPP) — BUKAN master_product_list yang
  // khusus OWNER/ADMIN dan akan ditolak AUTH2 untuk kasir.
  const [product, setProduct] = useState<StockSummaryItem | null>(null);
  const [productQuery, setProductQuery] = useState("");
  const [productResults, setProductResults] = useState<StockSummaryItem[]>([]);
  const [productOpen, setProductOpen] = useState(false);
  const [productSearching, setProductSearching] = useState(false);
  const [productSearchError, setProductSearchError] = useState<string | null>(null);
  const [productSearchNonce, setProductSearchNonce] = useState(0);
  const [activeSuggestion, setActiveSuggestion] = useState(-1);
  const [quantity, setQuantity] = useState("");
  const [note, setNote] = useState("");
  const [formError, setFormError] = useState<string | null>(null);
  const [formNotice, setFormNotice] = useState<string | null>(null);
  const [submitting, setSubmitting] = useState(false);
  const idempotencyKey = usePayloadIdempotencyKey();

  useEffect(() => {
    if (!isCashier || product) return;
    let active = true;
    setProductSearching(true);
    const timer = window.setTimeout(() => {
      void listStockSummary({
        search: productQuery.trim(),
        filter: "ALL",
        limit: 10,
        offset: 0,
      })
        .then((page) => {
          if (active) {
            setProductResults(page.items);
            setProductSearchError(null);
            setActiveSuggestion(page.items.length > 0 ? 0 : -1);
          }
        })
        .catch((err: unknown) => {
          if (active) {
            setProductResults([]);
            setProductSearchError(
              message(err, "Gagal memuat saran produk."),
            );
          }
        })
        .finally(() => {
          if (active) setProductSearching(false);
        });
    }, 300);
    return () => {
      active = false;
      window.clearTimeout(timer);
    };
  }, [isCashier, product, productQuery, productSearchNonce]);

  const selectProduct = (item: StockSummaryItem) => {
    setProduct(item);
    setProductQuery(item.name);
    setProductOpen(false);
    setActiveSuggestion(-1);
  };

  const changeProduct = () => {
    setProduct(null);
    setProductQuery("");
    setProductResults([]);
    setProductSearchError(null);
    setProductOpen(true);
    setActiveSuggestion(-1);
  };

  const onProductKeyDown = (event: React.KeyboardEvent<HTMLInputElement>) => {
    if (event.key === "ArrowDown") {
      event.preventDefault();
      setProductOpen(true);
      setActiveSuggestion((current) =>
        productResults.length === 0
          ? -1
          : Math.min(current + 1, productResults.length - 1),
      );
    } else if (event.key === "ArrowUp") {
      event.preventDefault();
      setActiveSuggestion((current) => Math.max(current - 1, 0));
    } else if (event.key === "Enter") {
      const picked = productResults[activeSuggestion];
      if (picked && productOpen) {
        event.preventDefault();
        selectProduct(picked);
      }
    } else if (event.key === "Escape") {
      setProductOpen(false);
    }
  };

  // --- Daftar permintaan ---
  const [requests, setRequests] = useState<StockTransferRequestListItem[]>([]);
  const [total, setTotal] = useState(0);
  const [counts, setCounts] = useState({ all: 0, pending: 0, approved: 0, rejected: 0 });
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [statusFilter, setStatusFilter] =
    useState<StockTransferRequestStatusFilter>("ALL");
  const [offset, setOffset] = useState(0);
  const [reload, setReload] = useState(0);

  // --- Tolak (ADMIN) ---
  const [rejecting, setRejecting] = useState<StockTransferRequestListItem | null>(null);
  const [rejectReason, setRejectReason] = useState("");
  const [rejectReasonError, setRejectReasonError] = useState<string | null>(null);
  const [rejectError, setRejectError] = useState<string | null>(null);
  const [rejectingSaving, setRejectingSaving] = useState(false);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void listStockTransferRequests({ status: statusFilter, limit: PAGE_SIZE, offset })
      .then((result) => {
        if (active) {
          setRequests(result.items);
          setTotal(result.total);
          setCounts(result.counts);
        }
      })
      .catch((err: unknown) => {
        if (active) setError(message(err, "Gagal memuat daftar permintaan."));
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [offset, reload, statusFilter]);

  const submitRequest = async () => {
    setFormError(null);
    setFormNotice(null);
    if (!product) {
      setFormError(
        productQuery.trim()
          ? "Pilih produk dari daftar saran."
          : "Pilih produk aktif terlebih dahulu.",
      );
      return;
    }
    const qtyText = quantity.trim().replace(",", ".");
    if (!/^\d+(?:\.\d{1,3})?$/.test(qtyText) || Number(qtyText) <= 0) {
      setFormError("Kuantitas harus lebih dari 0 dengan maksimal 3 angka desimal.");
      return;
    }
    if (note.trim().length > 500) {
      setFormError("Catatan maksimal 500 karakter.");
      return;
    }
    setSubmitting(true);
    try {
      const payload = {
        items: [{ productId: product.productId, quantity: qtyText }],
        note: note.trim() || null,
      };
      const result = await createStockTransferRequest({
        ...payload,
        idempotencyKey: idempotencyKey.get(payload),
      });
      idempotencyKey.reset();
      setFormNotice(`Permintaan ${result.requestNumber} diajukan dan menunggu persetujuan admin.`);
      setProduct(null);
      setProductQuery("");
      setQuantity("");
      setNote("");
      setReload((c) => c + 1);
    } catch (err) {
      setFormError(message(err, "Gagal mengajukan permintaan."));
    } finally {
      setSubmitting(false);
    }
  };

  const submitReject = async () => {
    if (!rejecting) return;
    if (rejectReason.trim().length < 3) {
      setRejectReasonError("Alasan penolakan wajib diisi minimal 3 karakter.");
      return;
    }
    setRejectingSaving(true);
    setRejectError(null);
    setRejectReasonError(null);
    try {
      await rejectStockTransferRequest({
        requestId: rejecting.requestId,
        reason: rejectReason.trim(),
      });
      setRejecting(null);
      setRejectReason("");
      setReload((c) => c + 1);
    } catch (err) {
      setRejectError(message(err, "Gagal menolak permintaan."));
    } finally {
      setRejectingSaving(false);
    }
  };

  const hasPrevious = offset > 0;
  const canGoNext = offset + requests.length < total;

  return (
    <section className="mx-auto max-w-5xl space-y-5" aria-labelledby="requests-title">
      <div>
        <h1 id="requests-title" className="text-2xl font-semibold text-on-surface">
          {isCashier ? "Permintaan Saya" : "Permintaan Pemindahan"}
        </h1>
        <p className="mt-2 text-sm text-on-surface-variant">
          {isCashier
            ? "Ajukan pemindahan Gudang ke Toko dan lihat statusnya di sini."
            : isAdmin
              ? "Setujui untuk membuat pemindahan, atau tolak dengan alasan."
              : "Daftar permintaan pemindahan dari kasir (hanya baca)."}
        </p>
      </div>

      {isCashier ? (
        <Card className="space-y-4 p-4 sm:p-5">
          <h2 className="font-semibold text-on-surface">Ajukan permintaan baru</h2>
          {formNotice ? (
            <p role="status" className="rounded-sm bg-success-container p-3 text-sm text-on-success-container">
              {formNotice}
            </p>
          ) : null}
          {formError ? (
            <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
              {formError}
            </p>
          ) : null}
          {product ? (
            <div className="flex flex-wrap items-center justify-between gap-3 rounded-sm border border-outline-variant bg-surface-container-low p-3">
              <div className="min-w-0">
                <p className="font-semibold text-on-surface">
                  {product.name}{" "}
                  <span className="font-mono text-xs font-normal text-on-surface-variant">
                    {product.sku}
                  </span>
                </p>
                <p className="mt-1 text-sm text-on-surface-variant tabular-nums">
                  Satuan {product.baseUnitName} · Stok di Gudang:{" "}
                  {formatQuantity(product.warehouseQty, product.baseUnitCode)}
                </p>
              </div>
              <Button variant="outlined" onClick={changeProduct}>
                Ganti
              </Button>
            </div>
          ) : (
            <div className="space-y-1">
              <TextField
                label="Produk"
                value={productQuery}
                placeholder="Cari nama atau SKU produk aktif"
                onChange={(event) => {
                  setProductQuery(event.target.value);
                  setProductOpen(true);
                }}
                onFocus={() => setProductOpen(true)}
                onKeyDown={onProductKeyDown}
                role="combobox"
                aria-expanded={productOpen}
                aria-controls="cashier-product-suggestions"
                aria-activedescendant={
                  activeSuggestion >= 0
                    ? `cashier-product-option-${activeSuggestion}`
                    : undefined
                }
                helperText={productSearching ? "Memuat saran produk..." : undefined}
              />
              {productSearchError ? (
                <div
                  role="alert"
                  className="flex flex-wrap items-center justify-between gap-3 rounded-sm bg-error-container p-3 text-sm text-on-error-container"
                >
                  <span>{productSearchError}</span>
                  <Button
                    variant="outlined"
                    onClick={() => setProductSearchNonce((c) => c + 1)}
                  >
                    Coba lagi
                  </Button>
                </div>
              ) : productOpen && !productSearching && productResults.length === 0 ? (
                <p role="status" className="rounded-sm bg-surface-container-low p-3 text-sm text-on-surface-variant">
                  Produk tidak ditemukan
                </p>
              ) : productOpen && productResults.length > 0 ? (
                <ul
                  id="cashier-product-suggestions"
                  role="listbox"
                  aria-label="Saran produk"
                  className="max-h-64 overflow-auto rounded-sm border border-outline-variant bg-surface-container-lowest"
                >
                  {productResults.map((item, index) => (
                    <li
                      key={item.productId}
                      id={`cashier-product-option-${index}`}
                      role="option"
                      aria-selected={index === activeSuggestion}
                    >
                      <button
                        type="button"
                        className={`flex min-h-11 w-full flex-col items-start gap-1 px-3 py-2 text-left hover:bg-surface-container-low ${
                          index === activeSuggestion ? "bg-surface-container-low" : ""
                        }`}
                        onMouseEnter={() => setActiveSuggestion(index)}
                        onClick={() => selectProduct(item)}
                      >
                        <span className="font-medium text-on-surface">
                          {item.name}{" "}
                          <span className="font-mono text-xs font-normal text-on-surface-variant">
                            {item.sku}
                          </span>
                        </span>
                        <span className="text-xs text-on-surface-variant tabular-nums">
                          {item.baseUnitName} · Stok di Gudang:{" "}
                          {formatQuantity(item.warehouseQty, item.baseUnitCode)}
                        </span>
                      </button>
                    </li>
                  ))}
                </ul>
              ) : null}
            </div>
          )}
          <div className="grid gap-3 sm:grid-cols-2">
            <TextField
              label={`Kuantitas${product ? ` (${product.baseUnitName})` : ""}`}
              value={quantity}
              inputMode="decimal"
              placeholder="0"
              onChange={(event) => setQuantity(event.target.value)}
            />
            <TextareaField
              label="Catatan (opsional)"
              value={note}
              rows={2}
              onChange={(event) => setNote(event.target.value)}
              placeholder="Contoh: untuk rak depan"
            />
          </div>
          <Button
            icon={<Send aria-hidden="true" size={17} />}
            disabled={submitting}
            onClick={() => void submitRequest()}
          >
            {submitting ? "Mengajukan..." : "Ajukan permintaan"}
          </Button>
        </Card>
      ) : (
        <div className="flex flex-wrap gap-2" aria-label="Jumlah permintaan per status">
          <StatusBadge kind="neutral">Semua ({counts.all})</StatusBadge>
          <StatusBadge kind="warning">Menunggu ({counts.pending})</StatusBadge>
          <StatusBadge kind="success">Disetujui ({counts.approved})</StatusBadge>
          <StatusBadge kind="error">Ditolak ({counts.rejected})</StatusBadge>
        </div>
      )}

      <Card className="p-4 sm:p-5">
        <SelectField
          label="Filter status permintaan"
          value={statusFilter}
          onChange={(event) => {
            setStatusFilter(event.target.value as StockTransferRequestStatusFilter);
            setOffset(0);
          }}
        >
          <option value="ALL">Semua status</option>
          <option value="PENDING">Menunggu</option>
          <option value="APPROVED">Disetujui</option>
          <option value="REJECTED">Ditolak</option>
        </SelectField>
      </Card>

      {loading ? (
        <div className="space-y-3" role="status" aria-label="Memuat permintaan">
          <Skeleton className="h-24 w-full" />
          <Skeleton className="h-24 w-full" />
          <Skeleton className="h-24 w-full" />
        </div>
      ) : error ? (
        <ErrorState description={error} onRetry={() => setReload((c) => c + 1)} />
      ) : requests.length === 0 ? (
        <Card>
          <EmptyState
            title="Belum ada permintaan"
            description={
              isCashier
                ? "Permintaan yang Anda ajukan akan muncul di sini."
                : "Permintaan dari kasir akan muncul di sini."
            }
          />
        </Card>
      ) : (
        <>
          <div className="space-y-3">
            {requests.map((request) => (
              <Card key={request.requestId} className="space-y-3 p-4">
                <div className="flex flex-wrap items-start justify-between gap-3">
                  <div>
                    <h2 className="font-mono text-sm font-semibold text-on-surface">
                      {request.requestNumber}
                    </h2>
                    <p className="mt-1 text-xs text-on-surface-variant tabular-nums">
                      {formatDateTimeWIB(request.createdAt)}
                      {!isCashier && request.requestedByName
                        ? ` · ${request.requestedByName}`
                        : ""}
                    </p>
                  </div>
                  {statusBadge(request.status)}
                </div>

                <ul className="space-y-1 text-sm">
                  {request.items.map((item) => (
                    <li key={item.productId} className="tabular-nums">
                      {item.productName} — {formatQuantity(item.quantity, item.unitCode)}
                    </li>
                  ))}
                </ul>

                {request.note ? (
                  <p className="text-sm text-on-surface-variant">Catatan: {request.note}</p>
                ) : null}
                {request.status === "REJECTED" && request.decisionReason ? (
                  <p className="text-sm text-on-surface-variant">
                    Alasan ditolak: {request.decisionReason}
                  </p>
                ) : null}
                {request.transferDocNumber ? (
                  <p className="text-sm tabular-nums">
                    Dokumen:{" "}
                    {canManage || role === "OWNER" ? (
                      <Link
                        to={`/stok/pindah/riwayat/${request.transferId ?? ""}`}
                        className="font-semibold text-on-surface underline"
                      >
                        {request.transferDocNumber}
                      </Link>
                    ) : (
                      <span className="font-mono">{request.transferDocNumber}</span>
                    )}
                  </p>
                ) : null}

                {canManage && request.status === "PENDING" ? (
                  <div className="flex flex-wrap gap-2 border-t border-outline-variant pt-3">
                    <Link
                      to={`/stok/pindah?permintaan=${request.requestId}`}
                      className="inline-flex min-h-11 items-center gap-2 rounded-sm bg-primary px-4 font-semibold text-on-primary hover:bg-primary/90"
                    >
                      <Check aria-hidden="true" size={17} />
                      Setujui
                    </Link>
                    <Button
                      variant="outlined"
                      icon={<X aria-hidden="true" size={17} />}
                      onClick={() => {
                        setRejecting(request);
                        setRejectReason("");
                        setRejectReasonError(null);
                        setRejectError(null);
                      }}
                    >
                      Tolak
                    </Button>
                  </div>
                ) : null}
              </Card>
            ))}
          </div>

          <div className="flex items-center justify-between gap-3">
            <p className="text-sm text-on-surface-variant">
              Menampilkan {total === 0 ? 0 : offset + 1}–{offset + requests.length} dari {total} permintaan
            </p>
            <div className="flex gap-2">
              <Button
                variant="outlined"
                disabled={!hasPrevious || loading}
                onClick={() => setOffset((current) => Math.max(0, current - PAGE_SIZE))}
              >
                Sebelumnya
              </Button>
              <Button
                variant="outlined"
                disabled={!canGoNext || loading}
                onClick={() => setOffset((current) => current + PAGE_SIZE)}
              >
                Selanjutnya
              </Button>
            </div>
          </div>
        </>
      )}

      <Modal
        open={rejecting !== null}
        onClose={() => {
          if (!rejectingSaving) setRejecting(null);
        }}
        title="Tolak permintaan"
        description={rejecting ? `Permintaan ${rejecting.requestNumber}` : undefined}
        variant="warning"
      >
        {rejectError ? (
          <p role="alert" className="mb-4 rounded-sm bg-error-container p-3 text-sm text-on-error-container">
            {rejectError}
          </p>
        ) : null}
        <div className="space-y-4">
          <TextareaField
            label="Alasan penolakan"
            value={rejectReason}
            error={rejectReasonError ?? undefined}
            onChange={(event) => {
              setRejectReason(event.target.value);
              setRejectReasonError(null);
            }}
            placeholder="Contoh: stok gudang belum tersedia"
          />
          <div className="flex justify-end gap-3">
            <Button variant="outlined" disabled={rejectingSaving} onClick={() => setRejecting(null)}>
              Batal
            </Button>
            <Button variant="danger" disabled={rejectingSaving} onClick={() => void submitReject()}>
              {rejectingSaving ? "Menolak..." : "Ya, tolak"}
            </Button>
          </div>
        </div>
      </Modal>
    </section>
  );
}
