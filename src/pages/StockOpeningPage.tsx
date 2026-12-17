import { useEffect, useMemo, useState } from "react";
import { Link } from "react-router-dom";
import { PackagePlus, Plus, Trash2 } from "lucide-react";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { SelectField, TextField } from "../components/ui/FormFields";
import { DateField } from "../components/ui/DateField";
import { Skeleton } from "../components/ui/Skeleton";
import { usePayloadIdempotencyKey } from "../utils/idempotency";
import {
  getProductLookups,
  listProductMaster,
  ProductServiceError,
  type ProductMasterItem,
  type Unit,
} from "../services/productService";
import {
  recordStockOpening,
  StockServiceError,
  type OpeningResult,
} from "../services/stockService";
import { formatQuantity, formatRupiah } from "../utils/formatters";

interface OpeningRow {
  key: number;
  product: ProductMasterItem | null;
  locationCode: "WAREHOUSE" | "STORE";
  quantity: string;
  unitCost: string;
  expiresAt: string;
  error: string | null;
}

let rowCounter = 0;
function emptyRow(): OpeningRow {
  rowCounter += 1;
  return {
    key: rowCounter,
    product: null,
    locationCode: "WAREHOUSE",
    quantity: "",
    unitCost: "",
    expiresAt: "",
    error: null,
  };
}

function parseQuantity(text: string): number | null {
  const trimmed = text.trim().replace(",", ".");
  if (!/^\d+(?:\.\d{1,3})?$/.test(trimmed)) return null;
  const value = Number(trimmed);
  return Number.isFinite(value) && value > 0 ? value : null;
}

function OpeningProductPicker({
  row,
  unitsById,
  onSelect,
}: {
  row: OpeningRow;
  unitsById: Map<string, Unit>;
  onSelect: (product: ProductMasterItem | null) => void;
}) {
  const [query, setQuery] = useState(row.product?.name ?? "");
  const [results, setResults] = useState<ProductMasterItem[]>([]);
  const [searching, setSearching] = useState(false);
  const [open, setOpen] = useState(false);

  useEffect(() => {
    if (row.product && query === row.product.name) {
      setResults([]);
      return;
    }
    let active = true;
    setSearching(true);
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
        })
        .finally(() => {
          if (active) setSearching(false);
        });
    }, 300);
    return () => {
      active = false;
      window.clearTimeout(timer);
    };
  }, [query, row.product]);

  const selectedUnit = row.product
    ? unitsById.get(row.product.base_unit_id)
    : undefined;

  return (
    <div className="space-y-1">
      <TextField
        label="Produk"
        value={query}
        placeholder="Cari nama atau SKU produk aktif"
        onChange={(event) => {
          setQuery(event.target.value);
          setOpen(true);
          if (row.product && event.target.value !== row.product.name) {
            onSelect(null);
          }
        }}
        onFocus={() => setOpen(true)}
        helperText={
          row.product
            ? `${row.product.sku} · satuan dasar ${selectedUnit?.name ?? "—"}${
                selectedUnit
                  ? selectedUnit.allow_fraction
                    ? " (boleh pecahan)"
                    : " (harus bilangan bulat)"
                  : ""
              }`
            : searching
              ? "Mencari produk..."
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
                <span className="font-medium text-on-surface">{product.name}</span>
                <span className="font-mono text-xs text-on-surface-variant">
                  {product.sku}
                </span>
              </button>
            </li>
          ))}
        </ul>
      ) : null}
    </div>
  );
}

export function StockOpeningPage() {
  const [units, setUnits] = useState<Unit[]>([]);
  const [lookupLoading, setLookupLoading] = useState(true);
  const [lookupError, setLookupError] = useState<string | null>(null);
  const [reloadLookup, setReloadLookup] = useState(0);

  const [rows, setRows] = useState<OpeningRow[]>(() => [emptyRow()]);
  const todayIso = useMemo(
    () => new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Jakarta" }).format(new Date()),
    [],
  );
  const [submitting, setSubmitting] = useState(false);
  const [submitError, setSubmitError] = useState<string | null>(null);
  const [success, setSuccess] = useState<OpeningResult | null>(null);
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

  const unitsById = useMemo(
    () => new Map(units.map((unit) => [unit.id, unit])),
    [units],
  );

  const updateRow = (key: number, patch: Partial<OpeningRow>) =>
    setRows((current) =>
      current.map((row) => (row.key === key ? { ...row, ...patch, error: patch.error ?? null } : row)),
    );

  const addRow = () => setRows((current) => [...current, emptyRow()]);
  const removeRow = (key: number) =>
    setRows((current) =>
      current.length <= 1 ? current : current.filter((row) => row.key !== key),
    );

  const totalValue = useMemo(() => {
    let total = 0;
    for (const row of rows) {
      const qty = parseQuantity(row.quantity);
      const cost = /^\d+$/.test(row.unitCost.trim()) ? Number(row.unitCost.trim()) : null;
      if (qty !== null && cost !== null) total += Math.round(qty * cost);
    }
    return total;
  }, [rows]);

  const validateRows = (): boolean => {
    let valid = true;
    const next = rows.map((row) => {
      let error: string | null = null;
      const qty = parseQuantity(row.quantity);
      const unit = row.product ? unitsById.get(row.product.base_unit_id) : undefined;
      if (!row.product) {
        error = "Pilih produk aktif terlebih dahulu.";
      } else if (qty === null) {
        error = "Kuantitas harus lebih dari 0 dengan maksimal 3 angka desimal.";
      } else if (unit && !unit.allow_fraction && !Number.isInteger(qty)) {
        error = `Satuan ${unit.name} tidak mengizinkan pecahan.`;
      } else if (!/^\d+$/.test(row.unitCost.trim())) {
        error = "HPP per satuan dasar harus Rupiah bulat (0 atau lebih).";
      } else if (row.expiresAt) {
        const today = new Date();
        today.setHours(0, 0, 0, 0);
        const expiry = new Date(`${row.expiresAt}T00:00:00`);
        if (Number.isNaN(expiry.getTime()) || expiry < today) {
          error = "Tanggal kedaluwarsa tidak boleh sebelum hari ini.";
        }
      }
      if (error) valid = false;
      return { ...row, error };
    });
    setRows(next);
    return valid;
  };

  const submit = async () => {
    setSubmitError(null);
    setSuccess(null);
    if (!validateRows()) return;

    setSubmitting(true);
    try {
      const payload = {
        items: rows.map((row) => ({
          productId: row.product?.id ?? "",
          locationCode: row.locationCode,
          quantity: row.quantity.trim().replace(",", "."),
          unitCost: row.unitCost.trim(),
          ...(row.expiresAt ? { expiresAt: row.expiresAt } : {}),
        })),
      };
      const result = await recordStockOpening({
        ...payload,
        idempotencyKey: idempotencyKey.get(payload),
      });
      setSuccess(result);
      idempotencyKey.reset();
      setRows([emptyRow()]);
    } catch (error) {
      const serviceError =
        error instanceof StockServiceError ? error : null;
      setSubmitError(
        serviceError?.message ?? "Gagal mencatat stok awal. Periksa kembali isian lalu coba lagi.",
      );
      if (serviceError?.details?.product_id) {
        const badProductId = String(serviceError.details.product_id);
        setRows((current) =>
          current.map((row) =>
            row.product?.id === badProductId
              ? { ...row, error: serviceError.message }
              : row,
          ),
        );
      }
    } finally {
      setSubmitting(false);
    }
  };

  if (lookupLoading) {
    return (
      <section className="mx-auto max-w-4xl space-y-3" role="status" aria-label="Memuat formulir stok awal">
        <Skeleton className="h-10 w-64" />
        <Skeleton className="h-40 w-full" />
        <Skeleton className="h-40 w-full" />
      </section>
    );
  }

  if (lookupError) {
    return (
      <section className="mx-auto max-w-4xl">
        <ErrorState
          description={lookupError}
          onRetry={() => setReloadLookup((current) => current + 1)}
        />
      </section>
    );
  }

  return (
    <section className="mx-auto max-w-4xl space-y-5" aria-labelledby="stock-opening-title">
      <div>
        <h1 id="stock-opening-title" className="text-2xl font-semibold text-on-surface">
          Catat Stok Awal
        </h1>
        <p className="mt-2 text-sm text-on-surface-variant">
          Masukkan stok yang sudah ada per batch. Kuantitas dan HPP memakai satuan
          dasar produk; validasi akhir tetap dari server.
        </p>
      </div>

      {success ? (
        <Card className="space-y-3 p-4 sm:p-5">
          <h2 className="font-semibold text-on-surface">Stok awal tercatat</h2>
          <p className="text-sm text-on-surface-variant">
            {success.batchCount} batch dibuat dengan total nilai{" "}
            <span className="font-semibold tabular-nums">
              {formatRupiah(success.totalValue)}
            </span>
            .
          </p>
          <ul className="space-y-1 text-sm">
            {success.items.map((item) => (
              <li key={item.batchId} className="tabular-nums">
                <span className="font-mono">{item.batchCode}</span> ·{" "}
                {formatQuantity(item.quantity)} di {item.locationCode === "WAREHOUSE" ? "Gudang" : "Toko"} ·{" "}
                {formatRupiah(item.value)}
              </li>
            ))}
          </ul>
          <Link
            to="/stok"
            className="inline-flex min-h-11 items-center rounded-sm bg-primary px-4 font-semibold text-on-primary hover:bg-primary/90"
          >
            Lihat daftar stok
          </Link>
        </Card>
      ) : null}

      {submitError ? (
        <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
          {submitError}
        </p>
      ) : null}

      <div className="space-y-4">
        {rows.map((row, index) => {
          const unit = row.product ? unitsById.get(row.product.base_unit_id) : undefined;
          return (
            <Card key={row.key} className="space-y-4 p-4 sm:p-5">
              <div className="flex items-center justify-between gap-3">
                <h2 className="font-semibold text-on-surface">Baris {index + 1}</h2>
                <Button
                  variant="outlined"
                  disabled={rows.length <= 1 || submitting}
                  onClick={() => removeRow(row.key)}
                  icon={<Trash2 aria-hidden="true" size={16} />}
                >
                  Hapus baris
                </Button>
              </div>

              <OpeningProductPicker
                row={row}
                unitsById={unitsById}
                onSelect={(product) =>
                  updateRow(row.key, { product, error: null })
                }
              />

              <div className="grid gap-3 sm:grid-cols-2">
                <SelectField
                  label="Lokasi"
                  value={row.locationCode}
                  onChange={(event) =>
                    updateRow(row.key, {
                      locationCode: event.target.value as OpeningRow["locationCode"],
                    })
                  }
                >
                  <option value="WAREHOUSE">Gudang</option>
                  <option value="STORE">Toko</option>
                </SelectField>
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
                <TextField
                  label="HPP per satuan dasar (Rp)"
                  value={row.unitCost}
                  inputMode="numeric"
                  placeholder="0"
                  onChange={(event) => updateRow(row.key, { unitCost: event.target.value })}
                />
                <DateField
                  label="Tanggal kedaluwarsa (opsional)"
                  value={row.expiresAt}
                  min={todayIso}
                  onChange={(iso) => updateRow(row.key, { expiresAt: iso })}
                />
              </div>

              {row.error ? (
                <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
                  {row.error}
                </p>
              ) : null}
            </Card>
          );
        })}
      </div>

      <div className="flex flex-wrap items-center justify-between gap-3">
        <Button variant="outlined" icon={<Plus aria-hidden="true" size={17} />} onClick={addRow} disabled={submitting}>
          Tambah baris
        </Button>
        <p className="text-sm text-on-surface-variant">
          {rows.length} baris · total nilai{" "}
          <span className="font-semibold tabular-nums text-on-surface">
            {formatRupiah(String(totalValue))}
          </span>
        </p>
      </div>

      <Button
        className="w-full sm:w-auto"
        icon={<PackagePlus aria-hidden="true" size={18} />}
        disabled={submitting}
        onClick={() => void submit()}
      >
        {submitting ? "Menyimpan..." : "Simpan stok awal"}
      </Button>

      {rows.length === 0 ? (
        <EmptyState title="Belum ada baris" description="Tambahkan baris stok awal." />
      ) : null}
    </section>
  );
}
