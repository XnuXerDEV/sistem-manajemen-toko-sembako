import { useEffect, useMemo, useState } from "react";
import { Link } from "react-router-dom";
import { ArrowLeft, PackagePlus, Plus, Trash2 } from "lucide-react";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { ErrorState } from "../components/ui/ErrorState";
import { Modal } from "../components/ui/Modal";
import { SelectField, TextField, TextareaField } from "../components/ui/FormFields";
import { DateField } from "../components/ui/DateField";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import { usePayloadIdempotencyKey } from "../utils/idempotency";
import {
  getProductConversions,
  getProductLookups,
  listProductMaster,
  ProductServiceError,
  type ProductConversion,
  type ProductMasterItem,
  type Unit,
} from "../services/productService";
import {
  listSuppliers,
  SupplierServiceError,
  type Supplier,
} from "../services/supplierService";
import {
  createPurchase,
  previewPurchase,
  PurchaseServiceError,
  type PurchaseCreateResult,
  type PurchasePreview,
} from "../services/purchaseService";
import { formatQuantity, formatRupiah } from "../utils/formatters";

const MAX_ROWS = 50;
/** Ambang peringatan perubahan modal acuan (persen); ubah di sini bila kebijakan berubah. */
const COST_CHANGE_WARNING_PERCENT = 10;

type SupplierMode = "fixed" | "temporary";
type PaymentChoice = "CASH" | "TRANSFER" | "TEMPO";

interface PurchaseRow {
  key: number;
  product: ProductMasterItem | null;
  unitId: string;
  quantity: string;
  unitPrice: string;
  expiresAt: string;
  error: string | null;
}

let rowCounter = 0;
function emptyRow(): PurchaseRow {
  rowCounter += 1;
  return { key: rowCounter, product: null, unitId: "", quantity: "", unitPrice: "", expiresAt: "", error: null };
}

function todayJakarta(): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Jakarta" }).format(new Date());
}

function parseQuantity(text: string): number | null {
  const trimmed = text.trim().replace(",", ".");
  if (!/^\d+(?:\.\d{1,3})?$/.test(trimmed)) return null;
  const value = Number(trimmed);
  return Number.isFinite(value) && value > 0 ? value : null;
}

function message(error: unknown, fallback: string): string {
  if (
    error instanceof PurchaseServiceError ||
    error instanceof ProductServiceError ||
    error instanceof SupplierServiceError
  ) {
    return error.message;
  }
  return fallback;
}

interface UnitOption {
  unitId: string;
  label: string;
  allowFraction: boolean;
}

export function PurchaseCreatePage() {
  const [units, setUnits] = useState<Unit[]>([]);
  const [lookupLoading, setLookupLoading] = useState(true);
  const [lookupError, setLookupError] = useState<string | null>(null);
  const [reloadLookup, setReloadLookup] = useState(0);
  const [conversionsByProduct, setConversionsByProduct] = useState<
    Record<string, ProductConversion[]>
  >({});

  const [supplierMode, setSupplierMode] = useState<SupplierMode>("fixed");
  const [supplierQuery, setSupplierQuery] = useState("");
  const [supplierResults, setSupplierResults] = useState<Supplier[]>([]);
  const [selectedSupplier, setSelectedSupplier] = useState<Supplier | null>(null);
  const [temporaryName, setTemporaryName] = useState("");

  const [supplierInvoice, setSupplierInvoice] = useState("");
  const [purchaseDate, setPurchaseDate] = useState(() => todayJakarta());
  const [location, setLocation] = useState<"WAREHOUSE" | "STORE">("WAREHOUSE");
  const [note, setNote] = useState("");

  const [rows, setRows] = useState<PurchaseRow[]>(() => [emptyRow()]);
  const [discount, setDiscount] = useState("0");

  const [paymentChoice, setPaymentChoice] = useState<PaymentChoice>("CASH");
  const [paidAmount, setPaidAmount] = useState("");

  const [preview, setPreview] = useState<{ signature: string; result: PurchasePreview } | null>(null);
  const [previewLoading, setPreviewLoading] = useState(false);
  const [previewError, setPreviewError] = useState<string | null>(null);

  const [submitError, setSubmitError] = useState<string | null>(null);
  const [submitting, setSubmitting] = useState(false);
  const [success, setSuccess] = useState<PurchaseCreateResult | null>(null);
  const [confirmOpen, setConfirmOpen] = useState(false);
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
        if (active) setLookupError(message(error, "Gagal memuat satuan produk."));
      })
      .finally(() => {
        if (active) setLookupLoading(false);
      });
    return () => {
      active = false;
    };
  }, [reloadLookup]);

  // Saran supplier tetap (aktif saja) untuk ADMIN.
  useEffect(() => {
    if (supplierMode !== "fixed" || selectedSupplier) return;
    let active = true;
    const timer = window.setTimeout(() => {
      void listSuppliers({ search: supplierQuery.trim(), status: "ACTIVE", limit: 10, offset: 0 })
        .then((page) => {
          if (active) setSupplierResults(page.items);
        })
        .catch(() => {
          if (active) setSupplierResults([]);
        });
    }, 300);
    return () => {
      active = false;
      window.clearTimeout(timer);
    };
  }, [selectedSupplier, supplierMode, supplierQuery]);

  const unitsById = useMemo(() => new Map(units.map((u) => [u.id, u])), [units]);

  const isTemporary = supplierMode === "temporary";
  const today = todayJakarta();

  const signature = useMemo(
    () =>
      JSON.stringify({
        discount: discount.trim(),
        items: rows.map((row) => [
          row.product?.id ?? null,
          row.unitId,
          row.quantity,
          row.unitPrice,
          row.expiresAt,
        ]),
      }),
    [discount, rows],
  );
  const previewStale = preview !== null && preview.signature !== signature;
  const previewTotal = preview && !previewStale ? Number(preview.result.total) : null;

  const paidLocked = isTemporary || paymentChoice === "TEMPO";
  const paidEffective = isTemporary && previewTotal !== null
    ? String(previewTotal)
    : paymentChoice === "TEMPO"
      ? "0"
      : paidAmount.trim();
  const paidParsed = /^\d+$/.test(paidEffective) ? Number(paidEffective) : null;
  const remainingPreview =
    previewTotal !== null && paidParsed !== null ? previewTotal - paidParsed : null;
  const paymentStatusPreview =
    previewTotal === null || paidParsed === null
      ? null
      : paidParsed === 0 && previewTotal > 0
        ? "UNPAID"
        : paidParsed < previewTotal
          ? "PARTIAL"
          : "PAID";

  const unitOptionsFor = (row: PurchaseRow): UnitOption[] => {
    if (!row.product) return [];
    const product = row.product;
    const baseUnit = unitsById.get(product.base_unit_id);
    const conversions = conversionsByProduct[product.id] ?? [];
    const options = new Map<string, UnitOption>();
    if (baseUnit) {
      options.set(baseUnit.id, {
        unitId: baseUnit.id,
        label: `${baseUnit.name} (${baseUnit.code}) — satuan dasar`,
        allowFraction: baseUnit.allow_fraction,
      });
    }
    for (const conversion of conversions) {
      const unit = unitsById.get(conversion.unit_id);
      if (!unit) continue;
      const factor = String(conversion.factor_to_base);
      options.set(unit.id, {
        unitId: unit.id,
        label: `${unit.name} (${unit.code}) — 1 ${unit.code} = ${formatQuantity(factor)} ${baseUnit?.code ?? ""}`.trim(),
        allowFraction: unit.allow_fraction,
      });
    }
    if (product.purchase_unit_id && !options.has(product.purchase_unit_id)) {
      const unit = unitsById.get(product.purchase_unit_id);
      if (unit) {
        options.set(unit.id, {
          unitId: unit.id,
          label: `${unit.name} (${unit.code}) — satuan pembelian`,
          allowFraction: unit.allow_fraction,
        });
      }
    }
    return [...options.values()];
  };

  const updateRow = (key: number, patch: Partial<PurchaseRow>) =>
    setRows((current) =>
      current.map((row) => (row.key === key ? { ...row, ...patch, error: patch.error ?? null } : row)),
    );

  const selectProduct = async (rowKey: number, product: ProductMasterItem | null) => {
    updateRow(rowKey, { product, unitId: product ? product.purchase_unit_id : "", error: null });
    if (product && !conversionsByProduct[product.id]) {
      try {
        const conversions = await getProductConversions(product.id);
        setConversionsByProduct((current) => ({ ...current, [product.id]: conversions }));
      } catch {
        setConversionsByProduct((current) => ({ ...current, [product.id]: [] }));
      }
    }
  };

  const validateHeader = (): boolean => {
    setSubmitError(null);
    setPreviewError(null);
    if (supplierMode === "fixed" && !selectedSupplier) {
      setPreviewError("Pilih supplier tetap terlebih dahulu.");
      return false;
    }
    if (supplierMode === "temporary") {
      const name = temporaryName.trim();
      if (name.length < 1 || name.length > 120) {
        setPreviewError("Nama supplier sementara wajib 1-120 karakter.");
        return false;
      }
    }
    if (supplierInvoice.trim().length > 60) {
      setPreviewError("Nomor nota supplier maksimal 60 karakter.");
      return false;
    }
    if (!purchaseDate || purchaseDate > today) {
      setPreviewError("Tanggal pembelian tidak boleh di masa depan.");
      return false;
    }
    if (note.trim().length > 500) {
      setPreviewError("Catatan maksimal 500 karakter.");
      return false;
    }
    if (!/^\d+$/.test(discount.trim() || "0")) {
      setPreviewError("Diskon nota harus Rupiah bulat >= 0.");
      return false;
    }
    return true;
  };

  const validateRows = (): boolean => {
    let valid = true;
    const seen = new Set<string>();
    const next = rows.map((row) => {
      let error: string | null = null;
      const qty = parseQuantity(row.quantity);
      const options = unitOptionsFor(row);
      const selectedUnit = options.find((o) => o.unitId === row.unitId);
      if (!row.product) {
        error = "Pilih produk aktif terlebih dahulu.";
      } else if (seen.has(row.product.id)) {
        error = "Produk yang sama tidak boleh dua kali dalam satu nota.";
      } else if (!row.unitId) {
        error = "Pilih satuan pembelian.";
      } else if (qty === null) {
        error = "Kuantitas harus lebih dari 0 dengan maksimal 3 angka desimal.";
      } else if (selectedUnit && !selectedUnit.allowFraction && !Number.isInteger(qty)) {
        error = "Satuan ini tidak mengizinkan pecahan.";
      } else if (!/^\d+$/.test(row.unitPrice.trim())) {
        error = "Harga beli harus Rupiah bulat >= 0.";
      } else if (row.expiresAt && row.expiresAt < today) {
        error = "Tanggal kedaluwarsa tidak boleh sudah lewat.";
      }
      if (row.product) seen.add(row.product.id);
      if (error) valid = false;
      return { ...row, error };
    });
    setRows(next);
    return valid;
  };

  const doPreview = async () => {
    if (!validateHeader() || !validateRows()) return;
    setPreviewLoading(true);
    try {
      const result = await previewPurchase({
        items: rows.map((row) => ({
          productId: row.product?.id ?? "",
          unitId: row.unitId,
          quantity: row.quantity.trim().replace(",", "."),
          unitPrice: row.unitPrice.trim(),
          expiresAt: row.expiresAt || null,
        })),
        discount: discount.trim() || "0",
      });
      setPreview({ signature, result });
      if (paymentChoice !== "TEMPO" && !isTemporary && paidAmount.trim() === "") {
        setPaidAmount(result.total);
      }
    } catch (error) {
      const serviceError = error instanceof PurchaseServiceError ? error : null;
      setPreviewError(message(error, "Gagal membuat pratinjau pembelian."));
      setPreview(null);
      if (serviceError?.details?.product_id) {
        const badId = String(serviceError.details.product_id);
        setRows((current) =>
          current.map((row) =>
            row.product?.id === badId ? { ...row, error: serviceError.message } : row,
          ),
        );
      }
    } finally {
      setPreviewLoading(false);
    }
  };

  const paymentValid =
    preview !== null &&
    !previewStale &&
    paidParsed !== null &&
    paidParsed >= 0 &&
    (previewTotal === null || paidParsed <= previewTotal) &&
    (!isTemporary || (previewTotal !== null && paidParsed === previewTotal));

  const submitCreate = async () => {
    setSubmitError(null);
    if (!paymentValid || previewTotal === null || paidParsed === null) return;
    if (note.trim().length > 500) {
      setSubmitError("Catatan maksimal 500 karakter.");
      return;
    }
    setSubmitting(true);
    try {
      const payload = {
        supplierId: supplierMode === "fixed" ? selectedSupplier?.id ?? null : null,
        supplierName: supplierMode === "temporary" ? temporaryName.trim() : null,
        supplierInvoice: supplierInvoice.trim() || null,
        location,
        purchaseDate: purchaseDate || null,
        items: rows.map((row) => ({
          productId: row.product?.id ?? "",
          unitId: row.unitId,
          quantity: row.quantity.trim().replace(",", "."),
          unitPrice: row.unitPrice.trim(),
          expiresAt: row.expiresAt || null,
        })),
        discount: discount.trim() || "0",
        paidAmount: String(paidParsed),
        paymentMethod: paymentChoice === "TEMPO" ? null : paymentChoice,
        note: note.trim() || null,
      };
      const result = await createPurchase({
        ...payload,
        idempotencyKey: idempotencyKey.get(payload),
      });
      setSuccess(result);
      idempotencyKey.reset();
      setConfirmOpen(false);
      setPreview(null);
    } catch (error) {
      const serviceError = error instanceof PurchaseServiceError ? error : null;
      setSubmitError(message(error, "Gagal mencatat pembelian. Periksa kembali lalu coba lagi."));
      setConfirmOpen(false);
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

  const resetForm = () => {
    setSuccess(null);
    setSubmitError(null);
    setPreview(null);
    setPreviewError(null);
    setRows([emptyRow()]);
    setDiscount("0");
    setPaidAmount("");
    setPaymentChoice("CASH");
    setSupplierInvoice("");
    setNote("");
    setPurchaseDate(todayJakarta());
    setLocation("WAREHOUSE");
    setSelectedSupplier(null);
    setSupplierQuery("");
    setTemporaryName("");
    setSupplierMode("fixed");
  };

  if (lookupLoading) {
    return (
      <section className="mx-auto max-w-4xl space-y-3" role="status" aria-label="Memuat formulir pembelian">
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
    <section className="mx-auto max-w-4xl space-y-5" aria-labelledby="purchase-create-title">
      <div>
        <Link to="/pembelian" className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface">
          <ArrowLeft aria-hidden="true" size={17} />
          Kembali ke daftar pembelian
        </Link>
        <h1 id="purchase-create-title" className="mt-2 text-2xl font-semibold text-on-surface">
          Catat Pembelian
        </h1>
        <p className="mt-2 text-sm text-on-surface-variant">
          Pembelian langsung diterima sebagai stok baru di lokasi pilihan.
        </p>
      </div>

      {success ? (
        <Card className="space-y-3 p-4 sm:p-5">
          <h2 className="font-semibold text-on-surface">
            Pembelian {success.docNumber} tersimpan
          </h2>
          <p className="text-sm tabular-nums">
            Total {formatRupiah(success.total)} · Dibayar {formatRupiah(success.paidTotal)} · Sisa{" "}
            {formatRupiah(success.remaining)} · Status {success.paymentStatus === "PAID" ? "Lunas" : success.paymentStatus === "PARTIAL" ? "Sebagian" : "Belum Bayar"}
          </p>
          <ul className="space-y-1 text-sm">
            {success.items.map((item) => (
              <li key={item.batchId} className="tabular-nums">
                <span className="font-mono">{item.batchCode}</span> · {item.productName} ·{" "}
                {formatQuantity(item.baseQuantity)} · HPP {formatRupiah(item.unitCost)}
              </li>
            ))}
          </ul>
          <div className="flex flex-wrap gap-2">
            <Link
              to={`/pembelian/${success.purchaseId}`}
              className="inline-flex min-h-11 items-center rounded-sm bg-primary px-4 font-semibold text-on-primary hover:bg-primary/90"
            >
              Lihat detail pembelian
            </Link>
            <Button variant="outlined" onClick={resetForm}>
              Catat Pembelian Lagi
            </Button>
          </div>
        </Card>
      ) : null}

      {submitError ? (
        <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
          {submitError}
        </p>
      ) : null}
      {previewError ? (
        <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
          {previewError}
        </p>
      ) : null}

      <Card className="space-y-4 p-4 sm:p-5">
        <fieldset>
          <legend className="text-sm font-semibold text-on-surface">Jenis supplier</legend>
          <div className="mt-2 flex flex-wrap gap-4">
            <label className="flex min-h-11 items-center gap-2 text-sm">
              <input
                type="radio"
                name="supplier-mode"
                checked={supplierMode === "fixed"}
                onChange={() => setSupplierMode("fixed")}
              />
              Supplier tetap
            </label>
            <label className="flex min-h-11 items-center gap-2 text-sm">
              <input
                type="radio"
                name="supplier-mode"
                checked={supplierMode === "temporary"}
                onChange={() => {
                  setSupplierMode("temporary");
                  if (paymentChoice === "TEMPO") setPaymentChoice("CASH");
                }}
              />
              Supplier sementara
            </label>
          </div>
        </fieldset>

        {isTemporary ? (
          <>
            <p role="status" className="rounded-sm bg-warning-container p-3 text-sm text-on-warning-container">
              Supplier sementara wajib dibayar lunas.
            </p>
            <TextField
              label="Nama supplier sementara"
              value={temporaryName}
              maxLength={120}
              onChange={(event) => setTemporaryName(event.target.value)}
              placeholder="Nama pada nota"
            />
          </>
        ) : selectedSupplier ? (
          <div className="flex flex-wrap items-center justify-between gap-3 rounded-sm border border-outline-variant bg-surface-container-low p-3">
            <p className="font-semibold text-on-surface">{selectedSupplier.name}</p>
            <Button
              variant="outlined"
              onClick={() => {
                setSelectedSupplier(null);
                setSupplierQuery("");
                setSupplierResults([]);
              }}
            >
              Ganti
            </Button>
          </div>
        ) : (
          <div className="space-y-1">
            <TextField
              label="Supplier tetap"
              value={supplierQuery}
              placeholder="Cari supplier aktif"
              onChange={(event) => {
                setSupplierQuery(event.target.value);
              }}
            />
            {supplierResults.length > 0 ? (
              <ul className="max-h-56 overflow-auto rounded-sm border border-outline-variant bg-surface-container-lowest" aria-label="Hasil pencarian supplier">
                {supplierResults.map((supplier) => (
                  <li key={supplier.id}>
                    <button
                      type="button"
                      className="flex min-h-11 w-full items-center px-3 py-2 text-left font-medium text-on-surface hover:bg-surface-container-low"
                      onClick={() => setSelectedSupplier(supplier)}
                    >
                      {supplier.name}
                    </button>
                  </li>
                ))}
              </ul>
            ) : null}
          </div>
        )}

        <div className="grid gap-3 sm:grid-cols-2">
          <TextField
            label="Nomor nota supplier (opsional)"
            value={supplierInvoice}
            maxLength={60}
            onChange={(event) => setSupplierInvoice(event.target.value)}
          />
          <DateField
            label="Tanggal pembelian"
            value={purchaseDate}
            max={today}
            onChange={setPurchaseDate}
            helperText="Tidak boleh di masa depan."
          />
          <SelectField
            label="Lokasi penerimaan"
            value={location}
            onChange={(event) => setLocation(event.target.value as "WAREHOUSE" | "STORE")}
          >
            <option value="WAREHOUSE">Gudang</option>
            <option value="STORE">Toko</option>
          </SelectField>
          <TextareaField
            label="Catatan (opsional)"
            value={note}
            rows={2}
            onChange={(event) => setNote(event.target.value)}
          />
        </div>
      </Card>

      <div className="space-y-4">
        {rows.map((row, index) => {
          const previewItem = preview?.result.items.find(
            (item) => item.productId === row.product?.id,
          );
          const change = previewItem?.costChangePercent
            ? Number(previewItem.costChangePercent)
            : null;
          const amber = change !== null && Math.abs(change) >= COST_CHANGE_WARNING_PERCENT;
          return (
            <Card key={row.key} className="space-y-4 p-4 sm:p-5">
              <div className="flex items-center justify-between gap-3">
                <h2 className="font-semibold text-on-surface">Barang {index + 1}</h2>
                <Button
                  variant="outlined"
                  disabled={rows.length <= 1 || submitting}
                  onClick={() => setRows((current) => current.filter((r) => r.key !== row.key))}
                  icon={<Trash2 aria-hidden="true" size={16} />}
                >
                  Hapus baris
                </Button>
              </div>

              <ProductRowPicker
                row={row}
                onSelect={(product) => void selectProduct(row.key, product)}
              />

              <div className="grid gap-3 sm:grid-cols-2">
                <SelectField
                  label="Satuan pembelian"
                  value={row.unitId}
                  disabled={!row.product}
                  onChange={(event) => updateRow(row.key, { unitId: event.target.value })}
                >
                  <option value="">Pilih satuan</option>
                  {unitOptionsFor(row).map((option) => (
                    <option key={option.unitId} value={option.unitId}>
                      {option.label}
                    </option>
                  ))}
                </SelectField>
                <TextField
                  label="Jumlah"
                  value={row.quantity}
                  inputMode="decimal"
                  placeholder="0"
                  onChange={(event) => updateRow(row.key, { quantity: event.target.value })}
                />
                <TextField
                  label="Harga beli per satuan pilihan (Rp)"
                  value={row.unitPrice}
                  inputMode="numeric"
                  placeholder="0"
                  onChange={(event) => updateRow(row.key, { unitPrice: event.target.value })}
                />
                <DateField
                  label="Kedaluwarsa (opsional)"
                  value={row.expiresAt}
                  min={today}
                  onChange={(iso) => updateRow(row.key, { expiresAt: iso })}
                />
              </div>

              {row.error ? (
                <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
                  {row.error}
                </p>
              ) : null}

              {preview && !previewStale && previewItem ? (
                <div className="space-y-2 rounded-sm bg-surface-container-low p-3 text-sm">
                  <p className="tabular-nums">
                    = {formatQuantity(previewItem.baseQuantity, (row.product ? unitsById.get(row.product.base_unit_id)?.code : undefined) ?? previewItem.unitCode)} · Subtotal baris{" "}
                    <span className="font-semibold">{formatRupiah(previewItem.lineTotal)}</span> · Diskon{" "}
                    {formatRupiah(previewItem.discountAllocated)} · HPP per satuan dasar{" "}
                    <span className="font-semibold">{formatRupiah(previewItem.unitCost)}</span>
                  </p>
                  {previewItem.currentReferenceCost !== null ? (
                    <p>
                      <StatusBadge kind={amber ? "warning" : "neutral"}>
                        Modal acuan {formatRupiah(previewItem.currentReferenceCost)} →{" "}
                        {formatRupiah(previewItem.unitCost)}
                        {change !== null ? `, ${change > 0 ? "+" : ""}${change}%` : ""}
                      </StatusBadge>
                    </p>
                  ) : (
                    <p>
                      <StatusBadge kind="neutral">
                        Modal acuan baru: {formatRupiah(previewItem.unitCost)}
                      </StatusBadge>
                    </p>
                  )}
                </div>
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
        <p className="text-sm text-on-surface-variant">
          {rows.length} baris (maks. {MAX_ROWS})
        </p>
      </div>

      <Card className="space-y-4 p-4 sm:p-5">
        <h2 className="font-semibold text-on-surface">Ringkasan nota</h2>
        <div className="grid gap-3 sm:grid-cols-3">
          <TextField
            label="Subtotal"
            value={preview && !previewStale ? formatRupiah(preview.result.subtotal) : "-"}
            disabled
          />
          <TextField
            label="Diskon nota (Rp)"
            value={discount}
            inputMode="numeric"
            placeholder="0"
            onChange={(event) => setDiscount(event.target.value)}
          />
          <TextField
            label="Total"
            value={preview && !previewStale ? formatRupiah(preview.result.total) : "-"}
            disabled
          />
        </div>

        <div className="grid gap-3 sm:grid-cols-2">
          <SelectField
            label="Pembayaran"
            value={paymentChoice}
            onChange={(event) => {
              const choice = event.target.value as PaymentChoice;
              setPaymentChoice(choice);
              if (choice === "TEMPO") setPaidAmount("0");
              else if (!isTemporary && previewTotal !== null && paidAmount.trim() === "") {
                setPaidAmount(String(previewTotal));
              }
            }}
          >
            <option value="CASH">Tunai</option>
            <option value="TRANSFER">Transfer</option>
            <option value="TEMPO" disabled={isTemporary}>
              Tempo (belum bayar)
            </option>
          </SelectField>
          <TextField
            label="Jumlah dibayar sekarang (Rp)"
            value={isTemporary && previewTotal !== null ? String(previewTotal) : paidAmount}
            inputMode="numeric"
            placeholder="0"
            disabled={paidLocked}
            onChange={(event) => setPaidAmount(event.target.value)}
            helperText={
              remainingPreview !== null
                ? `Sisa utang: ${formatRupiah(String(Math.max(0, remainingPreview)))}`
                : undefined
            }
          />
        </div>
        {paymentStatusPreview ? (
          <p className="text-sm text-on-surface-variant">
            Status pembayaran:{" "}
            {paymentStatusPreview === "PAID"
              ? "Lunas"
              : paymentStatusPreview === "PARTIAL"
                ? "Sebagian"
                : "Belum Bayar"}
          </p>
        ) : null}
      </Card>

      {previewStale ? (
        <p role="status" className="rounded-sm bg-surface-container-low p-3 text-sm text-on-surface-variant">
          Isian berubah sejak periksa terakhir. Klik Periksa Perhitungan lagi sebelum Simpan.
        </p>
      ) : null}

      <div className="flex flex-wrap gap-2">
        <Button variant="outlined" disabled={previewLoading || submitting} onClick={() => void doPreview()}>
          {previewLoading ? "Memeriksa..." : "Periksa Perhitungan"}
        </Button>
        <Button
          icon={<PackagePlus aria-hidden="true" size={18} />}
          disabled={!paymentValid || submitting}
          onClick={() => setConfirmOpen(true)}
        >
          Simpan Pembelian
        </Button>
      </div>

      <Modal
        open={confirmOpen}
        onClose={() => {
          if (!submitting) setConfirmOpen(false);
        }}
        title="Simpan pembelian?"
        description={preview ? `Total ${formatRupiah(preview.result.total)}` : undefined}
        variant="warning"
      >
        <div className="space-y-4">
          <p className="text-sm text-on-surface-variant">
            Status pembayaran:{" "}
            {paymentStatusPreview === "PAID"
              ? "Lunas"
              : paymentStatusPreview === "PARTIAL"
                ? "Sebagian"
                : "Belum Bayar"}{" "}
            · Lokasi penerimaan: {location === "WAREHOUSE" ? "Gudang" : "Toko"}. Stok akan
            bertambah dan pembelian tidak bisa dihapus.
          </p>
          <div className="flex justify-end gap-3">
            <Button variant="outlined" disabled={submitting} onClick={() => setConfirmOpen(false)}>
              Kembali periksa
            </Button>
            <Button disabled={submitting} onClick={() => void submitCreate()}>
              {submitting ? "Menyimpan..." : "Ya, simpan pembelian"}
            </Button>
          </div>
        </div>
      </Modal>
    </section>
  );
}

function ProductRowPicker({
  row,
  onSelect,
}: {
  row: PurchaseRow;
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
        status: "ACTIVE",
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

  return (
    <div className="space-y-1">
      <TextField
        label="Produk"
        value={query}
        placeholder="Cari nama atau SKU produk aktif"
        onChange={(event) => {
          setQuery(event.target.value);
          setOpen(true);
          if (row.product && event.target.value !== row.product.name) onSelect(null);
        }}
        onFocus={() => setOpen(true)}
        helperText={row.product ? row.product.sku : undefined}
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
                <span className="font-medium text-on-surface">{product.name}</span>
                <span className="font-mono text-xs text-on-surface-variant">{product.sku}</span>
              </button>
            </li>
          ))}
        </ul>
      ) : null}
    </div>
  );
}
