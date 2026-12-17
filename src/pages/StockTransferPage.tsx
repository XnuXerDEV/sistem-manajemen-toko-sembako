import { useEffect, useMemo, useState } from "react";
import { Link, useSearchParams } from "react-router-dom";
import { ArrowLeft, Eye, PackagePlus, Plus, Trash2 } from "lucide-react";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { ErrorState } from "../components/ui/ErrorState";
import { TextField, TextareaField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { usePayloadIdempotencyKey } from "../utils/idempotency";
import {
  getProduct,
  getProductLookups,
  listProductMaster,
  ProductServiceError,
  type ProductMasterItem,
  type Unit,
} from "../services/productService";
import {
  createStockTransfer,
  listStockTransferRequests,
  previewStockTransfer,
  StockServiceError,
  type StockTransferDirection,
  type StockTransferPreview,
  type StockTransferResult,
} from "../services/stockService";
import { formatQuantity, formatRupiah } from "../utils/formatters";

const MAX_ROWS = 50;

interface TransferRow {
  key: number;
  product: ProductMasterItem | null;
  quantity: string;
  error: string | null;
}

let rowCounter = 0;
function emptyRow(): TransferRow {
  rowCounter += 1;
  return { key: rowCounter, product: null, quantity: "", error: null };
}

function parseQuantity(text: string): number | null {
  const trimmed = text.trim().replace(",", ".");
  if (!/^\d+(?:\.\d{1,3})?$/.test(trimmed)) return null;
  const value = Number(trimmed);
  return Number.isFinite(value) && value > 0 ? value : null;
}

function formatReceivedDate(value: string | null): string {
  if (!value) return "-";
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(value);
  return match ? `${match[3]}-${match[2]}-${match[1]}` : value;
}

function ProductPicker({
  label,
  row,
  unitsById,
  onSelect,
}: {
  label: string;
  row: TransferRow;
  unitsById: Map<string, Unit>;
  onSelect: (product: ProductMasterItem | null) => void;
}) {
  const [query, setQuery] = useState(row.product?.name ?? "");
  const [results, setResults] = useState<ProductMasterItem[]>([]);
  const [open, setOpen] = useState(false);

  useEffect(() => {
    if (row.product && query === row.product.name) {
      setResults([]);
      return;
    }
    let active = true;
    const timer = window.setTimeout(() => {
      void listProductMaster({
        search: query.trim(),
        categoryId: null,
        status: "ALL",
        limit: 10,
        offset: 0,
      })
        .then((page) => {
          if (active) setResults(page.items);
        })
        .catch(() => {
          if (active) setResults([]);
        });
    }, 300);
    return () => {
      active = false;
      window.clearTimeout(timer);
    };
  }, [query, row.product]);

  const unit = row.product ? unitsById.get(row.product.base_unit_id) : undefined;

  return (
    <div className="space-y-1">
      <TextField
        label={label}
        value={query}
        placeholder="Cari nama atau SKU produk"
        onChange={(event) => {
          setQuery(event.target.value);
          setOpen(true);
          if (row.product && event.target.value !== row.product.name) onSelect(null);
        }}
        onFocus={() => setOpen(true)}
        helperText={
          row.product
            ? `${row.product.sku} · satuan dasar ${unit?.name ?? "—"}${
                row.product.is_active ? "" : " (nonaktif)"
              }`
            : undefined
        }
      />
      {open && !row.product && results.length > 0 ? (
        <ul
          className="max-h-56 overflow-auto rounded-sm border border-outline-variant bg-surface-container-lowest"
          aria-label="Hasil pencarian produk"
        >
          {results.map((product) => (
            <li key={product.id}>
              <button
                type="button"
                className="flex min-h-11 w-full items-center justify-between gap-3 px-3 py-2 text-left hover:bg-surface-container-low"
                onClick={() => {
                  onSelect(product);
                  setQuery(product.name);
                  setOpen(false);
                }}
              >
                <span className="font-medium text-on-surface">
                  {product.name}
                  {!product.is_active ? (
                    <span className="ml-2 text-xs text-on-surface-variant">(nonaktif)</span>
                  ) : null}
                </span>
                <span className="font-mono text-xs text-on-surface-variant">{product.sku}</span>
              </button>
            </li>
          ))}
        </ul>
      ) : null}
    </div>
  );
}

export function StockTransferPage() {
  const [searchParams] = useSearchParams();
  const requestId = searchParams.get("permintaan");
  const fromRequest = requestId !== null && requestId !== "";

  const [units, setUnits] = useState<Unit[]>([]);
  const [lookupLoading, setLookupLoading] = useState(true);
  const [lookupError, setLookupError] = useState<string | null>(null);
  const [reloadLookup, setReloadLookup] = useState(0);

  const [direction, setDirection] = useState<StockTransferDirection>("WAREHOUSE_TO_STORE");
  const [note, setNote] = useState("");
  const [noteError, setNoteError] = useState<string | null>(null);
  const [rows, setRows] = useState<TransferRow[]>(() => [emptyRow()]);

  const [requestLoading, setRequestLoading] = useState(fromRequest);
  const [requestError, setRequestError] = useState<string | null>(null);

  const [preview, setPreview] = useState<{
    signature: string;
    result: StockTransferPreview;
  } | null>(null);
  const [previewLoading, setPreviewLoading] = useState(false);
  const [previewError, setPreviewError] = useState<string | null>(null);

  const [submitting, setSubmitting] = useState(false);
  const [submitError, setSubmitError] = useState<string | null>(null);
  const [success, setSuccess] = useState<StockTransferResult | null>(null);
  const idempotencyKey = usePayloadIdempotencyKey();

  useEffect(() => {
    let active = true;
    setLookupLoading(true);
    setLookupError(null);
    void getProductLookups()
      .then((lookups) => {
        if (active) setUnits(lookups.units);
      })
      .catch((error: unknown) => {
        if (active) {
          setLookupError(
            error instanceof ProductServiceError
              ? error.message
              : "Gagal memuat satuan produk.",
          );
        }
      })
      .finally(() => {
        if (active) setLookupLoading(false);
      });
    return () => {
      active = false;
    };
  }, [reloadLookup]);

  const unitsById = useMemo(() => new Map(units.map((u) => [u.id, u])), [units]);

  // Mode permintaan: isi baris dari item permintaan, arah terkunci Gudang->Toko.
  useEffect(() => {
    if (!fromRequest) return;
    let active = true;
    setRequestLoading(true);
    setRequestError(null);
    void (async () => {
      const page = await listStockTransferRequests({ status: "PENDING", limit: 200, offset: 0 });
      const request = page.items.find((item) => item.requestId === requestId);
      if (!request) {
        throw new StockServiceError(
          "Permintaan tidak ditemukan atau sudah diproses.",
          "MD03",
        );
      }
      const filled: TransferRow[] = [];
      for (const item of request.items) {
        const prod = await getProduct(item.productId);
        filled.push({
          ...emptyRow(),
          product: {
            ...prod,
            normal_price: null,
            reference_cost: null,
            price_below_cost: false,
          },
          quantity: item.quantity,
        });
      }
      if (active) {
        setDirection("WAREHOUSE_TO_STORE");
        if (request.note) setNote(request.note);
        setRows(filled.length > 0 ? filled : [emptyRow()]);
      }
    })()
      .catch((error: unknown) => {
        if (active) {
          setRequestError(
            error instanceof StockServiceError || error instanceof ProductServiceError
              ? error.message
              : "Gagal memuat permintaan.",
          );
        }
      })
      .finally(() => {
        if (active) setRequestLoading(false);
      });
    return () => {
      active = false;
    };
  }, [fromRequest, requestId]);

  const signature = useMemo(
    () =>
      JSON.stringify({
        direction,
        items: rows.map((row) => [row.product?.id ?? null, row.quantity]),
      }),
    [direction, rows],
  );

  const previewStale = preview !== null && preview.signature !== signature;
  const previewHasError =
    preview?.result.items.some((item) => item.error !== null) ?? false;
  const canSave =
    preview !== null &&
    !previewStale &&
    !previewHasError &&
    !submitting &&
    (!fromRequest || !requestError);

  const updateRow = (key: number, patch: Partial<TransferRow>) =>
    setRows((current) =>
      current.map((row) => (row.key === key ? { ...row, ...patch, error: patch.error ?? null } : row)),
    );

  const validateRows = (): boolean => {
    let valid = true;
    const seen = new Set<string>();
    const next = rows.map((row) => {
      let error: string | null = null;
      const qty = parseQuantity(row.quantity);
      const unit = row.product ? unitsById.get(row.product.base_unit_id) : undefined;
      if (!row.product) {
        error = "Pilih produk terlebih dahulu.";
      } else if (seen.has(row.product.id)) {
        error = "Produk yang sama tidak boleh dua kali.";
      } else if (qty === null) {
        error = "Kuantitas harus lebih dari 0 dengan maksimal 3 angka desimal.";
      } else if (unit && !unit.allow_fraction && !Number.isInteger(qty)) {
        error = `Satuan ${unit.name} tidak mengizinkan pecahan.`;
      }
      if (row.product) seen.add(row.product.id);
      if (error) valid = false;
      return { ...row, error };
    });
    setRows(next);
    return valid;
  };

  const doPreview = async () => {
    setPreviewError(null);
    if (!validateRows()) return;
    setPreviewLoading(true);
    try {
      const result = await previewStockTransfer({
        direction,
        items: rows.map((row) => ({
          productId: row.product?.id ?? "",
          quantity: row.quantity.trim().replace(",", "."),
        })),
      });
      setPreview({ signature, result });
    } catch (error) {
      setPreviewError(
        error instanceof StockServiceError
          ? error.message
          : "Gagal membuat pratinjau pemindahan.",
      );
      setPreview(null);
    } finally {
      setPreviewLoading(false);
    }
  };

  const submit = async () => {
    setSubmitError(null);
    if (note.trim().length > 500) {
      setNoteError("Catatan maksimal 500 karakter.");
      return;
    }
    if (!canSave) return;
    setSubmitting(true);
    try {
      const payload = {
        direction,
        items: rows.map((row) => ({
          productId: row.product?.id ?? "",
          quantity: row.quantity.trim().replace(",", "."),
        })),
        note: note.trim() || null,
        requestId: fromRequest ? requestId : null,
      };
      const result = await createStockTransfer({
        ...payload,
        idempotencyKey: idempotencyKey.get(payload),
      });
      setSuccess(result);
      idempotencyKey.reset();
      setPreview(null);
    } catch (error) {
      const serviceError = error instanceof StockServiceError ? error : null;
      setSubmitError(
        serviceError?.message ?? "Gagal membuat pemindahan stok. Periksa kembali lalu coba lagi.",
      );
      if (serviceError?.details?.product_id) {
        const badId = String(serviceError.details.product_id);
        setRows((current) =>
          current.map((row) =>
            row.product?.id === badId ? { ...row, error: serviceError.message } : row,
          ),
        );
      }
    } finally {
      setSubmitting(false);
    }
  };

  if (lookupLoading || requestLoading) {
    return (
      <section className="mx-auto max-w-4xl space-y-3" role="status" aria-label="Memuat formulir pemindahan">
        <Skeleton className="h-10 w-64" />
        <Skeleton className="h-40 w-full" />
        <Skeleton className="h-40 w-full" />
      </section>
    );
  }

  if (lookupError) {
    return (
      <section className="mx-auto max-w-4xl">
        <ErrorState description={lookupError} onRetry={() => setReloadLookup((c) => c + 1)} />
      </section>
    );
  }

  return (
    <section className="mx-auto max-w-4xl space-y-5" aria-labelledby="transfer-title">
      <div>
        <Link to="/stok" className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface">
          <ArrowLeft aria-hidden="true" size={17} />
          Kembali ke daftar stok
        </Link>
        <h1 id="transfer-title" className="mt-2 text-2xl font-semibold text-on-surface">
          Pindahkan Stok
        </h1>
        <p className="mt-2 text-sm text-on-surface-variant">
          {fromRequest
            ? "Memenuhi permintaan kasir Gudang ke Toko. Batch diambil FIFO dari Gudang."
            : "Batch dan HPP ikut berpindah. Alokasi batch ditampilkan lewat tombol Periksa sebelum disimpan."}
        </p>
      </div>

      {requestError ? (
        <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
          {requestError}
        </p>
      ) : null}

      {success ? (
        <Card className="space-y-3 p-4 sm:p-5">
          <h2 className="font-semibold text-on-surface">
            Pemindahan {success.docNumber} tersimpan
          </h2>
          <ul className="space-y-2 text-sm">
            {success.items.map((item) => (
              <li key={item.transferItemId}>
                <span className="font-semibold tabular-nums">
                  {formatQuantity(item.quantity)}
                </span>{" "}
                dari {item.allocations.map((a) => a.batchCode).join(", ")}
              </li>
            ))}
          </ul>
          <div className="flex flex-wrap gap-2">
            <Link
              to={`/stok/pindah/riwayat/${success.transferId}`}
              className="inline-flex min-h-11 items-center gap-2 rounded-sm bg-primary px-4 font-semibold text-on-primary hover:bg-primary/90"
            >
              <Eye aria-hidden="true" size={17} />
              Lihat detail
            </Link>
            <Link
              to="/stok/pindah/riwayat"
              className="inline-flex min-h-11 items-center rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
            >
              Lihat riwayat
            </Link>
          </div>
        </Card>
      ) : null}

      {submitError ? (
        <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
          {submitError}
        </p>
      ) : null}

      <Card className="space-y-4 p-4 sm:p-5">
        <fieldset>
          <legend className="text-sm font-semibold text-on-surface">Arah pemindahan</legend>
          <div className="mt-2 flex flex-wrap gap-4">
            <label className="flex min-h-11 items-center gap-2 text-sm">
              <input
                type="radio"
                name="direction"
                value="WAREHOUSE_TO_STORE"
                checked={direction === "WAREHOUSE_TO_STORE"}
                disabled={fromRequest}
                onChange={() => setDirection("WAREHOUSE_TO_STORE")}
              />
              Gudang ke Toko
            </label>
            <label className="flex min-h-11 items-center gap-2 text-sm">
              <input
                type="radio"
                name="direction"
                value="STORE_TO_WAREHOUSE"
                checked={direction === "STORE_TO_WAREHOUSE"}
                disabled={fromRequest}
                onChange={() => setDirection("STORE_TO_WAREHOUSE")}
              />
              Toko ke Gudang
            </label>
          </div>
          {fromRequest ? (
            <p className="mt-1 text-sm text-on-surface-variant">
              Arah dikunci dari permintaan kasir: Gudang ke Toko.
            </p>
          ) : null}
        </fieldset>

        <TextareaField
          label="Catatan (opsional)"
          value={note}
          rows={2}
          error={noteError ?? undefined}
          onChange={(event) => {
            setNote(event.target.value);
            setNoteError(null);
          }}
          placeholder="Contoh: untuk rak depan"
        />
      </Card>

      <div className="space-y-4">
        {rows.map((row, index) => {
          const unit = row.product ? unitsById.get(row.product.base_unit_id) : undefined;
          const previewItem = preview?.result.items.find(
            (item) => item.productId === row.product?.id,
          );
          return (
            <Card key={row.key} className="space-y-4 p-4 sm:p-5">
              <div className="flex items-center justify-between gap-3">
                <h2 className="font-semibold text-on-surface">Baris {index + 1}</h2>
                <Button
                  variant="outlined"
                  disabled={rows.length <= 1 || submitting}
                  onClick={() =>
                    setRows((current) => current.filter((r) => r.key !== row.key))
                  }
                  icon={<Trash2 aria-hidden="true" size={16} />}
                >
                  Hapus baris
                </Button>
              </div>

              <div className="grid gap-3 sm:grid-cols-2">
                <ProductPicker
                  label="Produk"
                  row={row}
                  unitsById={unitsById}
                  onSelect={(product) => updateRow(row.key, { product, error: null })}
                />
                <TextField
                  label={`Kuantitas${unit ? ` (${unit.name})` : ""}`}
                  value={row.quantity}
                  inputMode="decimal"
                  placeholder="0"
                  onChange={(event) => updateRow(row.key, { quantity: event.target.value })}
                  helperText={
                    unit
                      ? unit.allow_fraction
                        ? "Boleh berupa pecahan."
                        : "Harus bilangan bulat."
                      : undefined
                  }
                />
              </div>

              {row.error ? (
                <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
                  {row.error}
                </p>
              ) : null}

              {preview && !previewStale && previewItem ? (
                previewItem.error ? (
                  <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
                    {previewItem.error.message}
                  </p>
                ) : (
                  <div className="space-y-2 rounded-sm bg-surface-container-low p-3 text-sm">
                    <p className="tabular-nums">
                      Tersedia di {preview.result.fromLocationCode === "WAREHOUSE" ? "Gudang" : "Toko"}:{" "}
                      <span className="font-semibold">
                        {formatQuantity(previewItem.available ?? "0", previewItem.unitCode ?? undefined)}
                      </span>
                    </p>
                    <ul className="space-y-1">
                      {previewItem.allocations.map((alloc) => (
                        <li key={alloc.batchId} className="flex flex-wrap gap-x-2 tabular-nums">
                          <span className="font-mono">{alloc.batchCode}</span>
                          <span>{formatQuantity(alloc.quantity, previewItem.unitCode ?? undefined)}</span>
                          <span>{formatRupiah(alloc.unitCost)}</span>
                          <span className="text-on-surface-variant">
                            diterima {formatReceivedDate(alloc.receivedAt)}
                          </span>
                        </li>
                      ))}
                    </ul>
                  </div>
                )
              ) : null}
            </Card>
          );
        })}
      </div>

      <div className="flex flex-wrap items-center justify-between gap-3">
        <Button
          variant="outlined"
          icon={<Plus aria-hidden="true" size={17} />}
          disabled={rows.length >= MAX_ROWS || submitting}
          onClick={() => setRows((current) => [...current, emptyRow()])}
        >
          Tambah baris
        </Button>
        <p className="text-sm text-on-surface-variant">{rows.length} baris (maks. {MAX_ROWS})</p>
      </div>

      {previewError ? (
        <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
          {previewError}
        </p>
      ) : null}
      {previewStale ? (
        <p role="status" className="rounded-sm bg-surface-container-low p-3 text-sm text-on-surface-variant">
          Isian berubah sejak periksa terakhir. Klik Periksa lagi sebelum Simpan.
        </p>
      ) : null}

      <div className="flex flex-wrap gap-2">
        <Button variant="outlined" disabled={previewLoading || submitting} onClick={() => void doPreview()}>
          {previewLoading ? "Memeriksa..." : "Periksa"}
        </Button>
        <Button
          icon={<PackagePlus aria-hidden="true" size={18} />}
          disabled={!canSave}
          onClick={() => void submit()}
        >
          {submitting ? "Menyimpan..." : "Simpan pemindahan"}
        </Button>
      </div>
      {!preview && !success ? (
        <p className="text-sm text-on-surface-variant">
          Periksa dulu untuk melihat alokasi FIFO dan stok tersedia; tombol Simpan aktif setelahnya.
        </p>
      ) : null}
    </section>
  );
}
