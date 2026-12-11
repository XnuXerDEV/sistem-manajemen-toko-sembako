import { useEffect, useMemo, useState, type FormEvent } from "react";
import { AlertTriangle, Eye, EyeOff, Pencil, Plus } from "lucide-react";
import { Link } from "react-router-dom";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Modal } from "../components/ui/Modal";
import { SelectField, TextareaField, TextField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  getProduct,
  getProductConversions,
  getProductLookups,
  listProducts,
  type Product,
  type ProductConversion,
  type Unit,
} from "../services/productService";
import {
  CustomerPriceServiceError,
  deactivateCustomerPrice,
  listCustomerPriceHistory,
  listCustomerPrices,
  listProductCustomerPrices,
  setCustomerPrice,
  type CustomerPriceHistory,
  type CustomerPriceRule,
  type ProductCustomerPrice,
} from "../services/customerPriceService";
import {
  getProductCost,
  getProfileNames,
  type MarginLowWarning,
  type ProductCost,
} from "../services/pricingService";
import {
  formatDateTimeWIB,
  formatRupiah,
} from "../utils/formatters";
import {
  belowCost,
  estimatedMarginPercent,
  factorForUnit,
  floorRupiah,
  formatPercent,
} from "../utils/pricingMath";

function message(error: unknown, fallback: string): string {
  return error instanceof CustomerPriceServiceError
    ? error.message
    : fallback;
}

interface ProductFact {
  product: Product;
  cost: ProductCost | null;
  conversions: ProductConversion[];
}

async function loadProductFacts(
  productIds: string[],
): Promise<{ facts: Map<string, ProductFact | null>; failed: number }> {
  const ids = Array.from(new Set(productIds));
  const facts = new Map<string, ProductFact | null>();
  let next = 0;
  let failed = 0;
  await Promise.all(
    Array.from({ length: Math.min(4, ids.length) }, async () => {
      while (next < ids.length) {
        const productId = ids[next++];
        try {
          const [product, cost, conversions] = await Promise.all([
            getProduct(productId),
            getProductCost(productId),
            getProductConversions(productId),
          ]);
          facts.set(productId, { product, cost, conversions });
        } catch {
          failed += 1;
          facts.set(productId, null);
        }
      }
    }),
  );
  return { facts, failed };
}

function MarginWarning({ warning }: { warning: MarginLowWarning }) {
  return (
    <div
      role="status"
      className="rounded-md border border-warning/30 bg-warning-container p-4 text-on-warning-container"
    >
      <div className="flex items-start gap-3">
        <AlertTriangle aria-hidden="true" className="mt-0.5 shrink-0" size={19} />
        <div>
          <p className="font-semibold">{warning.message}</p>
          <p className="mt-1 text-sm">
            Margin {formatPercent(warning.margin_percent)}; batas minimum{" "}
            {formatPercent(warning.min_margin_percent)}.
          </p>
        </div>
      </div>
    </div>
  );
}

function CustomerPriceEditor({
  open,
  customerId,
  editing,
  existing,
  onClose,
  onEditExisting,
  onSaved,
}: {
  open: boolean;
  customerId: string;
  editing: CustomerPriceRule | null;
  existing: CustomerPriceRule[];
  onClose: () => void;
  onEditExisting: (rule: CustomerPriceRule) => void;
  onSaved: (warnings: MarginLowWarning[]) => void;
}) {
  const [units, setUnits] = useState<Unit[]>([]);
  const [search, setSearch] = useState("");
  const [debouncedSearch, setDebouncedSearch] = useState("");
  const [products, setProducts] = useState<Product[]>([]);
  const [selectedProduct, setSelectedProduct] = useState<Product | null>(null);
  const [unitId, setUnitId] = useState("");
  const [conversions, setConversions] = useState<ProductConversion[]>([]);
  const [cost, setCost] = useState<ProductCost | null>(null);
  const [loadingDetails, setLoadingDetails] = useState(false);
  const [price, setPrice] = useState("");
  const [reason, setReason] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [lookupError, setLookupError] = useState<string | null>(null);
  const [detailsError, setDetailsError] = useState<string | null>(null);
  const [productSearchError, setProductSearchError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    if (!open) return;
    setSearch("");
    setDebouncedSearch("");
    setProducts([]);
    setSelectedProduct(null);
    setUnitId(editing?.unit_id ?? "");
    setConversions([]);
    setCost(null);
    setPrice(editing?.price ?? "");
    setReason("");
    setError(null);
    setLookupError(null);
    setDetailsError(null);
    setProductSearchError(null);
    void getProductLookups()
      .then((lookups) => setUnits(lookups.units))
      .catch((loadError: unknown) =>
        setLookupError(message(loadError, "Gagal memuat satuan.")),
      );
    if (editing) {
      setLoadingDetails(true);
      void getProduct(editing.product_id)
        .then(setSelectedProduct)
        .catch((loadError: unknown) =>
          setDetailsError(message(loadError, "Gagal memuat produk.")),
        )
        .finally(() => setLoadingDetails(false));
    }
  }, [editing, open]);

  useEffect(() => {
    if (!open || editing) return;
    const timer = window.setTimeout(
      () => setDebouncedSearch(search.trim()),
      300,
    );
    return () => window.clearTimeout(timer);
  }, [editing, open, search]);

  useEffect(() => {
    if (!open || editing) return;
    let active = true;
    setProductSearchError(null);
    void listProducts({
      search: debouncedSearch,
      categoryId: null,
      isActive: true,
      cursor: null,
      limit: 50,
    })
      .then((page) => {
        if (active) setProducts(page.items);
      })
      .catch((loadError: unknown) => {
        if (active) {
          setProductSearchError(message(loadError, "Gagal mencari produk."));
        }
      });
    return () => {
      active = false;
    };
  }, [debouncedSearch, editing, open]);

  useEffect(() => {
    if (!open || !selectedProduct) return;
    let active = true;
    setLoadingDetails(true);
    setDetailsError(null);
    void Promise.all([
      getProductCost(selectedProduct.id),
      getProductConversions(selectedProduct.id),
    ])
      .then(([loadedCost, loadedConversions]) => {
        if (!active) return;
        setCost(loadedCost);
        setConversions(loadedConversions);
      })
      .catch((loadError: unknown) => {
        if (active) {
          setDetailsError(message(loadError, "Gagal memuat HPP dan konversi produk."));
          setCost(null);
          setConversions([]);
        }
      })
      .finally(() => {
        if (active) setLoadingDetails(false);
      });
    return () => {
      active = false;
    };
  }, [open, selectedProduct]);

  const availableUnits = useMemo(
    () =>
      selectedProduct
        ? units.filter(
            (unit) =>
              unit.is_active &&
              (unit.id === selectedProduct.base_unit_id ||
                conversions.some((conversion) => conversion.unit_id === unit.id)),
          )
        : [],
    [conversions, selectedProduct, units],
  );
  const factor = selectedProduct
    ? factorForUnit(unitId, selectedProduct, conversions)
    : null;
  const floor =
    factor && cost?.reference_cost !== null && cost?.reference_cost !== undefined
      ? floorRupiah(cost.reference_cost, factor)
      : null;
  const margin =
    factor && cost?.reference_cost !== null && cost?.reference_cost !== undefined
      ? estimatedMarginPercent(price.trim(), cost.reference_cost, factor)
      : null;
  const duplicate = !editing
    ? existing.find(
        (rule) =>
          rule.is_active &&
          rule.product_id === selectedProduct?.id &&
          rule.unit_id === unitId,
      ) ?? null
    : null;

  const selectProduct = (productId: string) => {
    const product = products.find((item) => item.id === productId) ?? null;
    setSelectedProduct(product);
    setUnitId(product?.base_unit_id ?? "");
    setError(null);
  };

  const save = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setError(null);
    if (!selectedProduct || !unitId) {
      setError("Pilih produk dan satuan harga.");
      return;
    }
    if (!availableUnits.some((unit) => unit.id === unitId)) {
      setError("Pilih satuan aktif yang tersedia untuk produk ini.");
      return;
    }
    if (loadingDetails) {
      setError("Tunggu sampai HPP dan satuan produk selesai dimuat.");
      return;
    }
    if (!cost || cost.reference_cost === null) {
      setError("HPP referensi belum ditetapkan. Tetapkan HPP pada detail produk terlebih dahulu.");
      return;
    }
    if (duplicate) return;
    setSaving(true);
    try {
      const warnings = await setCustomerPrice({
        customerId,
        productId: selectedProduct.id,
        unitId,
        price,
        reason,
      });
      onSaved(warnings);
    } catch (saveError) {
      setError(message(saveError, "Gagal menyimpan harga khusus pelanggan."));
    } finally {
      setSaving(false);
    }
  };

  return (
    <Modal
      open={open}
      onClose={() => {
        if (!saving) onClose();
      }}
      title={editing ? "Ubah Harga Khusus" : "Tambah Harga Khusus"}
      description={
        editing
          ? "Produk dan satuan dikunci. Untuk menggantinya, nonaktifkan aturan ini lalu tambahkan aturan baru."
          : "Harga khusus hanya berlaku untuk pelanggan ini. Server memvalidasi batas HPP saat disimpan."
      }
    >
      <form onSubmit={save} className="space-y-3">
        {error ? (
          <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
            {error}
          </p>
        ) : null}
        {lookupError ? (
          <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
            {lookupError}
          </p>
        ) : null}
        {detailsError ? (
          <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
            {detailsError}
          </p>
        ) : null}
        {productSearchError ? (
          <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
            {productSearchError}
          </p>
        ) : null}
        {editing ? (
          <div className="rounded-sm bg-surface-container-low p-3 text-sm">
            <p className="font-semibold">{editing.product_name}</p>
            <p className="mt-1 font-mono text-xs text-on-surface-variant">
              {editing.sku} · {editing.unit_code}
            </p>
          </div>
        ) : (
          <>
            <TextField
              label="Cari produk"
              type="search"
              value={search}
              placeholder="Nama atau SKU"
              onChange={(event) => setSearch(event.target.value)}
            />
            <SelectField
              label="Produk aktif"
              value={selectedProduct?.id ?? ""}
              onChange={(event) => selectProduct(event.target.value)}
            >
              <option value="">Pilih produk</option>
              {products.map((product) => (
                <option key={product.id} value={product.id}>
                  {product.name} ({product.sku})
                </option>
              ))}
            </SelectField>
          </>
        )}
        {selectedProduct ? (
          <SelectField
            label="Satuan"
            value={unitId}
            disabled={Boolean(editing) || loadingDetails}
            onChange={(event) => setUnitId(event.target.value)}
          >
            {availableUnits.map((unit) => {
              const unitFactor = factorForUnit(
                unit.id,
                selectedProduct,
                conversions,
              );
              return (
                <option key={unit.id} value={unit.id}>
                  {unit.name} ({unit.code}) · faktor {unitFactor ?? "—"}
                </option>
              );
            })}
          </SelectField>
        ) : null}
        {selectedProduct && loadingDetails ? (
          <p role="status" className="text-sm text-on-surface-variant">
            Memuat HPP dan konversi satuan…
          </p>
        ) : null}
        {selectedProduct && cost?.reference_cost === null ? (
          <p className="rounded-sm bg-warning-container p-3 text-sm text-on-warning-container">
            HPP referensi belum ditetapkan. Tetapkan HPP pada tab HPP Referensi di{" "}
            <Link
              to={`/produk/${selectedProduct.id}`}
              className="font-semibold underline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
            >
              detail produk
            </Link>{" "}
            sebelum menyimpan harga khusus.
          </p>
        ) : null}
        {floor !== null ? (
          <div className="rounded-sm bg-surface-container-low p-3 text-xs leading-5 text-on-surface-variant">
            <p>
              Batas bawah: HPP {formatRupiah(cost?.reference_cost ?? "0")} × faktor{" "}
              {factor} = {formatRupiah(floor)}
            </p>
            <p className="mt-0.5">
              Perkiraan margin: {margin ?? "Masukkan harga bulat positif."}
            </p>
            <p className="mt-0.5">Keputusan akhir tetap mengikuti validasi server.</p>
          </div>
        ) : null}
        {duplicate ? (
          <div className="space-y-2 rounded-sm bg-warning-container p-3 text-sm text-on-warning-container">
            <p>Sudah ada harga khusus aktif untuk kombinasi ini.</p>
            <Button
              type="button"
              variant="outlined"
              onClick={() => onEditExisting(duplicate)}
            >
              Ubah harga yang sudah ada
            </Button>
          </div>
        ) : null}
        <TextField
          label="Harga Tetap (Rp)"
          value={price}
          required
          inputMode="numeric"
          pattern="[0-9]+"
          helperText="Masukkan Rupiah bulat tanpa titik atau koma."
          onChange={(event) => setPrice(event.target.value)}
        />
        <TextareaField
          label="Alasan perubahan (wajib)"
          value={reason}
          required
          rows={3}
          onChange={(event) => setReason(event.target.value)}
        />
        <div className="flex justify-end gap-3">
          <Button type="button" variant="outlined" disabled={saving} onClick={onClose}>
            Batal
          </Button>
          <Button
            type="submit"
            disabled={
              saving ||
              loadingDetails ||
              Boolean(lookupError) ||
              Boolean(detailsError) ||
              Boolean(productSearchError) ||
              !selectedProduct ||
              !unitId ||
              !availableUnits.some((unit) => unit.id === unitId) ||
              !cost ||
              cost.reference_cost === null ||
              Boolean(duplicate)
            }
          >
            {saving ? "Menyimpan..." : "Simpan Harga Khusus"}
          </Button>
        </div>
      </form>
    </Modal>
  );
}

function DeactivateCustomerPriceDialog({
  rule,
  onClose,
  onDeactivated,
}: {
  rule: CustomerPriceRule | null;
  onClose: () => void;
  onDeactivated: () => void;
}) {
  const [reason, setReason] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    setReason("");
    setError(null);
  }, [rule]);

  const submit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (!rule) return;
    setError(null);
    setSaving(true);
    try {
      await deactivateCustomerPrice(rule.rule_id, reason);
      onDeactivated();
    } catch (saveError) {
      setError(message(saveError, "Gagal menonaktifkan harga khusus."));
    } finally {
      setSaving(false);
    }
  };

  return (
    <Modal
      open={rule !== null}
      onClose={() => {
        if (!saving) onClose();
      }}
      title="Nonaktifkan Harga Khusus"
      description="Aturan ini tidak akan digunakan untuk transaksi baru."
      variant="warning"
    >
      <form onSubmit={submit} className="space-y-4">
        <p className="font-semibold">
          {rule?.product_name} · {rule?.unit_code} · {rule ? formatRupiah(rule.price) : ""}
        </p>
        {error ? (
          <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
            {error}
          </p>
        ) : null}
        <TextareaField
          label="Alasan penonaktifan (wajib)"
          value={reason}
          required
          rows={3}
          onChange={(event) => setReason(event.target.value)}
        />
        <div className="flex justify-end gap-3">
          <Button type="button" variant="outlined" disabled={saving} onClick={onClose}>
            Batal
          </Button>
          <Button type="submit" variant="danger" disabled={saving}>
            {saving ? "Menyimpan..." : "Ya, nonaktifkan"}
          </Button>
        </div>
      </form>
    </Modal>
  );
}

function CustomerPriceRows({
  rows,
  facts,
  canWrite,
  onEdit,
  onDeactivate,
}: {
  rows: CustomerPriceRule[];
  facts: Map<string, ProductFact | null>;
  canWrite: boolean;
  onEdit: (rule: CustomerPriceRule) => void;
  onDeactivate: (rule: CustomerPriceRule) => void;
}) {
  const lowerBound = (rule: CustomerPriceRule): string | null => {
    const fact = facts.get(rule.product_id);
    if (!fact?.cost?.reference_cost) return null;
    const factor = factorForUnit(rule.unit_id, fact.product, fact.conversions);
    return factor ? floorRupiah(fact.cost.reference_cost, factor) : null;
  };
  const isBelowCost = (rule: CustomerPriceRule) => {
    const fact = facts.get(rule.product_id);
    const factor = fact?.product
      ? factorForUnit(rule.unit_id, fact.product, fact.conversions)
      : null;
    return Boolean(
      rule.is_active &&
        belowCost(rule.price, fact?.cost?.reference_cost ?? null, factor),
    );
  };

  return (
    <>
      <div className="space-y-3 lg:hidden">
        {rows.map((rule) => (
          <Card key={rule.rule_id} className="space-y-3 p-4">
            <div className="flex items-start justify-between gap-3">
              <div className="min-w-0">
                <h3 className="font-semibold">{rule.product_name}</h3>
                <p className="mt-1 font-mono text-xs text-on-surface-variant">{rule.sku}</p>
              </div>
              <StatusBadge kind={rule.is_active ? "success" : "neutral"}>
                {rule.is_active ? "Aktif" : "Nonaktif"}
              </StatusBadge>
            </div>
            <dl className="grid grid-cols-2 gap-3 text-sm">
              <div><dt className="text-on-surface-variant">Satuan</dt><dd>{rule.unit_code}</dd></div>
              <div><dt className="text-on-surface-variant">Harga tetap</dt><dd className="font-semibold tabular-nums">{formatRupiah(rule.price)}</dd></div>
              <div><dt className="text-on-surface-variant">Batas bawah</dt><dd className="tabular-nums">{lowerBound(rule) ? formatRupiah(lowerBound(rule)!) : "—"}</dd></div>
            </dl>
            {isBelowCost(rule) ? <StatusBadge kind="warning">Harga di bawah modal</StatusBadge> : null}
            {canWrite && rule.is_active ? (
              <div className="flex gap-2">
                <Button variant="outlined" className="flex-1" icon={<Pencil aria-hidden="true" size={16} />} onClick={() => onEdit(rule)}>
                  Ubah
                </Button>
                <Button variant="danger" className="flex-1" onClick={() => onDeactivate(rule)}>
                  Nonaktifkan
                </Button>
              </div>
            ) : null}
          </Card>
        ))}
      </div>
      <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
        <table className="w-full border-collapse text-left text-sm">
          <thead className="bg-surface-container-low text-on-surface-variant">
            <tr>
              <th scope="col" className="px-4 py-3 font-medium">Produk</th>
              <th scope="col" className="px-4 py-3 font-medium">Satuan</th>
              <th scope="col" className="px-4 py-3 font-medium">Harga Tetap</th>
              <th scope="col" className="px-4 py-3 font-medium">Batas Bawah</th>
              <th scope="col" className="px-4 py-3 font-medium">Status</th>
              {canWrite ? <th scope="col" className="px-4 py-3 text-right font-medium">Aksi</th> : null}
            </tr>
          </thead>
          <tbody className="divide-y divide-outline-variant">
            {rows.map((rule) => (
              <tr key={rule.rule_id}>
                <td className="px-4 py-3">
                  <p className="font-medium">{rule.product_name}</p>
                  <p className="mt-1 font-mono text-xs text-on-surface-variant">{rule.sku}</p>
                </td>
                <td className="px-4 py-3">{rule.unit_code}</td>
                <td className="px-4 py-3 font-semibold tabular-nums">
                  {formatRupiah(rule.price)}
                  {isBelowCost(rule) ? <div className="mt-1"><StatusBadge kind="warning">Harga di bawah modal</StatusBadge></div> : null}
                </td>
                <td className="px-4 py-3 tabular-nums">
                  {lowerBound(rule) ? formatRupiah(lowerBound(rule)!) : "—"}
                </td>
                <td className="px-4 py-3">
                  <StatusBadge kind={rule.is_active ? "success" : "neutral"}>
                    {rule.is_active ? "Aktif" : "Nonaktif"}
                  </StatusBadge>
                </td>
                {canWrite ? (
                  <td className="px-4 py-2">
                    {rule.is_active ? (
                      <div className="flex justify-end gap-2">
                        <Button variant="outlined" icon={<Pencil aria-hidden="true" size={16} />} onClick={() => onEdit(rule)}>
                          Ubah
                        </Button>
                        <Button variant="danger" onClick={() => onDeactivate(rule)}>
                          Nonaktifkan
                        </Button>
                      </div>
                    ) : null}
                  </td>
                ) : null}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </>
  );
}

function HistoryRows({
  rows,
  names,
}: {
  rows: CustomerPriceHistory[];
  names: Map<string, string>;
}) {
  return (
    <>
      <div className="space-y-3 lg:hidden">
        {rows.map((row) => (
          <Card key={row.id} className="space-y-2 p-4">
            <div className="flex items-start justify-between gap-3">
              <div>
                <p className="font-semibold">{row.product_name}</p>
                <p className="font-mono text-xs text-on-surface-variant">{row.sku}</p>
              </div>
              <span className="text-sm">{row.unit_code}</span>
            </div>
            <p className="tabular-nums">
              {row.old_price === null ? "Baru" : formatRupiah(row.old_price)} →{" "}
              {formatRupiah(row.new_price)}
            </p>
            <p className="text-sm text-on-surface-variant">{row.reason}</p>
            <p className="text-xs text-on-surface-variant">
              Ditetapkan oleh {names.get(row.changed_by) ?? "Pengguna"} ·{" "}
              {formatDateTimeWIB(row.changed_at)}
            </p>
          </Card>
        ))}
      </div>
      <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
        <table className="w-full border-collapse text-left text-sm">
          <thead className="bg-surface-container-low text-on-surface-variant">
            <tr>
              <th scope="col" className="px-4 py-3 font-medium">Waktu</th>
              <th scope="col" className="px-4 py-3 font-medium">Produk</th>
              <th scope="col" className="px-4 py-3 font-medium">Satuan</th>
              <th scope="col" className="px-4 py-3 font-medium">Harga lama → baru</th>
              <th scope="col" className="px-4 py-3 font-medium">Alasan</th>
              <th scope="col" className="px-4 py-3 font-medium">Pengubah</th>
            </tr>
          </thead>
          <tbody className="divide-y divide-outline-variant">
            {rows.map((row) => (
              <tr key={row.id}>
                <td className="whitespace-nowrap px-4 py-3 text-xs">{formatDateTimeWIB(row.changed_at)}</td>
                <td className="px-4 py-3">
                  <p className="font-medium">{row.product_name}</p>
                  <p className="mt-1 font-mono text-xs text-on-surface-variant">{row.sku}</p>
                </td>
                <td className="px-4 py-3">{row.unit_code}</td>
                <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                  {row.old_price === null ? "Baru" : formatRupiah(row.old_price)} →{" "}
                  {formatRupiah(row.new_price)}
                </td>
                <td className="max-w-xs px-4 py-3">{row.reason}</td>
                <td className="px-4 py-3">Ditetapkan oleh {names.get(row.changed_by) ?? "Pengguna"}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </>
  );
}

export function CustomerSpecialPricingPanel({
  customerId,
  customerActive,
  canWrite,
  activeTab,
}: {
  customerId: string;
  customerActive: boolean;
  canWrite: boolean;
  activeTab: "prices" | "history";
}) {
  const [rules, setRules] = useState<CustomerPriceRule[]>([]);
  const [facts, setFacts] = useState<Map<string, ProductFact | null>>(new Map());
  const [costFailures, setCostFailures] = useState(0);
  const [pricesLoading, setPricesLoading] = useState(true);
  const [pricesError, setPricesError] = useState<string | null>(null);
  const [history, setHistory] = useState<CustomerPriceHistory[]>([]);
  const [names, setNames] = useState<Map<string, string>>(new Map());
  const [hasMore, setHasMore] = useState(false);
  const [historyLoading, setHistoryLoading] = useState(true);
  const [historyMoreLoading, setHistoryMoreLoading] = useState(false);
  const [historyError, setHistoryError] = useState<string | null>(null);
  const [profileError, setProfileError] = useState<string | null>(null);
  const [showInactive, setShowInactive] = useState(false);
  const [reloadToken, setReloadToken] = useState(0);
  const [editorOpen, setEditorOpen] = useState(false);
  const [editing, setEditing] = useState<CustomerPriceRule | null>(null);
  const [deactivating, setDeactivating] = useState<CustomerPriceRule | null>(null);
  const [notice, setNotice] = useState<MarginLowWarning | null>(null);
  const [success, setSuccess] = useState<string | null>(null);

  useEffect(() => {
    let active = true;
    setPricesLoading(true);
    setPricesError(null);
    void listCustomerPrices(customerId, showInactive)
      .then(async (loadedRules) => {
        if (!active) return;
        setRules(loadedRules);
        const loadedFacts = await loadProductFacts(
          loadedRules.map((item) => item.product_id),
        );
        if (!active) return;
        setFacts(loadedFacts.facts);
        setCostFailures(loadedFacts.failed);
      })
      .catch((loadError: unknown) => {
        if (active) {
          setPricesError(message(loadError, "Gagal memuat harga khusus pelanggan."));
        }
      })
      .finally(() => {
        if (active) setPricesLoading(false);
      });
    return () => {
      active = false;
    };
  }, [customerId, reloadToken, showInactive]);

  useEffect(() => {
    let active = true;
    setHistoryLoading(true);
    setHistoryError(null);
    setProfileError(null);
    setHistory([]);
    setHasMore(false);
    void listCustomerPriceHistory({ customerId, cursor: null })
      .then(async (page) => {
        if (!active) return;
        setHistory(page.items);
        setHasMore(page.hasMore);
        try {
          const loadedNames = await getProfileNames(
            page.items.map((row) => row.changed_by),
          );
          if (active) setNames(loadedNames);
        } catch {
          if (active) {
            setNames(new Map());
            setProfileError("Nama pengubah tidak dapat dimuat; ditampilkan sebagai Pengguna.");
          }
        }
      })
      .catch((loadError: unknown) => {
        if (active) {
          setHistoryError(message(loadError, "Gagal memuat riwayat harga khusus."));
        }
      })
      .finally(() => {
        if (active) setHistoryLoading(false);
      });
    return () => {
      active = false;
    };
  }, [customerId, reloadToken]);

  const visibleRules = useMemo(
    () => rules.filter((rule) => showInactive || rule.is_active),
    [rules, showInactive],
  );

  const loadMoreHistory = async () => {
    const cursor = history[history.length - 1];
    if (!cursor || historyMoreLoading) return;
    setHistoryMoreLoading(true);
    setHistoryError(null);
    try {
      const page = await listCustomerPriceHistory({
        customerId,
        cursor: { changed_at: cursor.changed_at, id: cursor.id },
      });
      setHistory((current) => [...current, ...page.items]);
      setHasMore(page.hasMore);
      try {
        const loadedNames = await getProfileNames(
          page.items.map((row) => row.changed_by),
        );
        setNames((current) => new Map([...current, ...loadedNames]));
      } catch {
        setProfileError("Nama pengubah tidak dapat dimuat; ditampilkan sebagai Pengguna.");
      }
    } catch (loadError) {
      setHistoryError(message(loadError, "Gagal memuat riwayat harga khusus."));
    } finally {
      setHistoryMoreLoading(false);
    }
  };

  const onSaved = (warnings: MarginLowWarning[]) => {
    setEditorOpen(false);
    setEditing(null);
    setNotice(warnings[0] ?? null);
    setSuccess("Harga khusus berhasil disimpan.");
    setReloadToken((current) => current + 1);
  };

  const onDeactivated = () => {
    setDeactivating(null);
    setSuccess("Harga khusus dinonaktifkan.");
    setReloadToken((current) => current + 1);
  };

  return (
    <section className="space-y-4" aria-label="Harga khusus pelanggan">
      {customerActive && canWrite ? (
        <div className="flex flex-wrap items-center justify-between gap-3">
          <h2 className="text-lg font-semibold text-on-surface">
            {activeTab === "prices" ? "Daftar Harga Khusus Aktif" : "Riwayat Harga Khusus"}
          </h2>
          {activeTab === "prices" ? (
            <Button
              disabled={pricesLoading || Boolean(pricesError)}
              icon={<Plus aria-hidden="true" size={18} />}
              onClick={() => {
                setEditing(null);
                setEditorOpen(true);
              }}
            >
              Tambah Harga Khusus
            </Button>
          ) : null}
        </div>
      ) : (
        <h2 className="text-lg font-semibold text-on-surface">
          {activeTab === "prices" ? "Daftar Harga Khusus" : "Riwayat Harga Khusus"}
        </h2>
      )}
      {!customerActive ? (
        <p className="rounded-sm bg-surface-container-low p-3 text-sm text-on-surface-variant">
          Pelanggan nonaktif; harga khusus hanya dapat dilihat.
        </p>
      ) : null}
      {success ? (
        <p role="status" className="rounded-sm bg-success-container px-4 py-3 text-sm text-on-success-container">
          {success}
          <button
            type="button"
            aria-label="Tutup pemberitahuan"
            className="ml-3 min-h-11 px-2 font-semibold underline"
            onClick={() => setSuccess(null)}
          >
            Tutup
          </button>
        </p>
      ) : null}
      {notice ? <MarginWarning warning={notice} /> : null}
      {activeTab === "prices" ? (
        <>
          <div className="flex flex-wrap items-center justify-between gap-3">
            <p className="text-sm text-on-surface-variant">
              Batas bawah dihitung dari HPP referensi produk dan faktor satuan.
            </p>
            <Button
              variant="outlined"
              icon={showInactive ? <EyeOff aria-hidden="true" size={17} /> : <Eye aria-hidden="true" size={17} />}
              onClick={() => setShowInactive((current) => !current)}
            >
              {showInactive ? "Sembunyikan nonaktif" : "Tampilkan nonaktif"}
            </Button>
          </div>
          {costFailures ? (
            <p role="status" className="rounded-sm bg-warning-container p-3 text-sm text-on-warning-container">
              HPP atau konversi gagal dimuat untuk {costFailures} produk; batas bawah dan lencana tidak tersedia untuk produk tersebut.
            </p>
          ) : null}
          {pricesLoading ? (
            <div role="status" aria-label="Memuat harga khusus" className="space-y-3">
              <Skeleton className="h-14 w-full" />
              <Skeleton className="h-28 w-full" />
            </div>
          ) : pricesError ? (
            <ErrorState
              description={pricesError}
              onRetry={() => setReloadToken((current) => current + 1)}
            />
          ) : visibleRules.length === 0 ? (
            <Card>
              <EmptyState
                title="Belum ada harga khusus"
                description={
                  showInactive
                    ? "Tidak ada aturan harga untuk filter yang dipilih."
                    : "Harga khusus yang aktif untuk pelanggan ini akan tampil di sini."
                }
                action={
                  customerActive && canWrite
                    ? <Button onClick={() => setEditorOpen(true)}>Tambah Harga Khusus</Button>
                    : null
                }
              />
            </Card>
          ) : (
            <CustomerPriceRows
              rows={visibleRules}
              facts={facts}
              canWrite={customerActive && canWrite}
              onEdit={(rule) => {
                setEditing(rule);
                setEditorOpen(true);
              }}
              onDeactivate={setDeactivating}
            />
          )}
        </>
      ) : (
        <>
          <p className="text-sm text-on-surface-variant">
            Penonaktifan dicatat dengan harga lama dan baru yang sama, sehingga tidak dapat dibedakan sempurna dari penyimpanan harga yang sama.
          </p>
          {profileError ? (
            <p role="status" className="rounded-sm bg-warning-container p-3 text-sm text-on-warning-container">
              {profileError}
            </p>
          ) : null}
          {historyLoading ? (
            <div role="status" aria-label="Memuat riwayat harga khusus" className="space-y-3">
              <Skeleton className="h-14 w-full" />
              <Skeleton className="h-28 w-full" />
            </div>
          ) : historyError && history.length === 0 ? (
            <ErrorState
              description={historyError}
              onRetry={() => setReloadToken((current) => current + 1)}
            />
          ) : history.length === 0 ? (
            <Card>
              <EmptyState
                title="Belum ada riwayat harga khusus"
                description="Perubahan harga pelanggan akan tercatat di sini."
              />
            </Card>
          ) : (
            <>
              {historyError ? (
                <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
                  {historyError}
                </p>
              ) : null}
              <HistoryRows rows={history} names={names} />
              {hasMore ? (
                <Button
                  variant="outlined"
                  disabled={historyMoreLoading}
                  onClick={() => void loadMoreHistory()}
                >
                  {historyMoreLoading ? "Memuat..." : "Muat lebih banyak"}
                </Button>
              ) : null}
            </>
          )}
        </>
      )}
      <CustomerPriceEditor
        open={editorOpen}
        customerId={customerId}
        editing={editing}
        existing={rules}
        onClose={() => setEditorOpen(false)}
        onEditExisting={(rule) => {
          setEditing(rule);
          setEditorOpen(false);
          window.setTimeout(() => setEditorOpen(true), 0);
        }}
        onSaved={onSaved}
      />
      <DeactivateCustomerPriceDialog
        rule={deactivating}
        onClose={() => setDeactivating(null)}
        onDeactivated={onDeactivated}
      />
    </section>
  );
}

export function ProductCustomerPricesPanel({
  product,
  conversions,
}: {
  product: Product;
  conversions: ProductConversion[];
}) {
  const [rows, setRows] = useState<ProductCustomerPrice[]>([]);
  const [cost, setCost] = useState<ProductCost | null>(null);
  const [loading, setLoading] = useState(true);
  const [costLoading, setCostLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [costError, setCostError] = useState<string | null>(null);
  const [showInactive, setShowInactive] = useState(false);
  const [reloadToken, setReloadToken] = useState(0);
  const [costRetry, setCostRetry] = useState(0);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void listProductCustomerPrices(product.id, showInactive)
      .then((loadedRows) => {
        if (!active) return;
        setRows(loadedRows);
      })
      .catch((loadError: unknown) => {
        if (active) {
          setError(message(loadError, "Gagal memuat harga khusus produk."));
        }
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [product.id, reloadToken, showInactive]);

  useEffect(() => {
    let active = true;
    setCostLoading(true);
    setCostError(null);
    void getProductCost(product.id)
      .then((loadedCost) => {
        if (active) setCost(loadedCost);
      })
      .catch((loadError: unknown) => {
        if (active) {
          setCostError(message(loadError, "Gagal memuat HPP referensi."));
        }
      })
      .finally(() => {
        if (active) setCostLoading(false);
      });
    return () => {
      active = false;
    };
  }, [costRetry, product.id]);

  if (loading || costLoading) {
    return (
      <div role="status" aria-label="Memuat harga khusus produk" className="space-y-3">
        <Skeleton className="h-14 w-full" />
        <Skeleton className="h-28 w-full" />
      </div>
    );
  }
  if (error || costError || !cost) {
    return (
      <ErrorState
        description={error ?? costError ?? "Data HPP referensi tidak tersedia."}
        onRetry={() => {
          setReloadToken((current) => current + 1);
          setCostRetry((current) => current + 1);
        }}
      />
    );
  }

  const factorFor = (unitId: string) => factorForUnit(unitId, product, conversions);
  const below = (row: ProductCustomerPrice) =>
    row.is_active &&
    belowCost(
      row.price,
      cost.reference_cost,
      factorFor(row.unit_id),
    );
  const floor = (row: ProductCustomerPrice) => {
    const factor = factorFor(row.unit_id);
    return cost.reference_cost !== null && factor
      ? floorRupiah(cost.reference_cost, factor)
      : null;
  };
  const visibleRows = rows.filter((row) => showInactive || row.is_active);

  return (
    <section className="space-y-4" aria-labelledby="product-customer-prices-title">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h2 id="product-customer-prices-title" className="text-lg font-semibold">
            Harga Khusus Pelanggan
          </h2>
          <p className="mt-1 text-sm text-on-surface-variant">
            Ubah harga khusus dari halaman pelanggan.
          </p>
        </div>
        <Button
          variant="outlined"
          icon={showInactive ? <EyeOff aria-hidden="true" size={17} /> : <Eye aria-hidden="true" size={17} />}
          onClick={() => setShowInactive((current) => !current)}
        >
          {showInactive ? "Sembunyikan nonaktif" : "Tampilkan nonaktif"}
        </Button>
      </div>
      {visibleRows.length === 0 ? (
        <Card>
          <EmptyState
            title="Belum ada harga khusus"
            description={
              showInactive
                ? "Tidak ada aturan harga untuk filter yang dipilih."
                : "Pelanggan dengan harga khusus produk ini akan tampil di sini."
            }
          />
        </Card>
      ) : (
        <>
          <div className="space-y-3 lg:hidden">
            {visibleRows.map((row) => (
              <Card key={row.rule_id} className="space-y-3 p-4">
                <div className="flex flex-wrap items-start justify-between gap-2">
                  <Link
                    to={`/pelanggan/${row.customer_id}`}
                    className="min-h-11 font-semibold text-primary underline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                  >
                    {row.customer_name}
                  </Link>
                  <StatusBadge kind={row.is_active ? "success" : "neutral"}>
                    {row.is_active ? "Aktif" : "Nonaktif"}
                  </StatusBadge>
                </div>
                <p className="text-sm text-on-surface-variant">{row.customer_category} · {row.unit_code}</p>
                <p className="font-semibold tabular-nums">{formatRupiah(row.price)}</p>
                <p className="text-sm text-on-surface-variant">
                  Batas bawah: {floor(row) ? formatRupiah(floor(row)!) : "—"}
                </p>
                {below(row) ? <StatusBadge kind="warning">Harga di bawah modal</StatusBadge> : null}
              </Card>
            ))}
          </div>
          <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
            <table className="w-full border-collapse text-left text-sm">
              <thead className="bg-surface-container-low text-on-surface-variant">
                <tr>
                  <th scope="col" className="px-4 py-3 font-medium">Pelanggan</th>
                  <th scope="col" className="px-4 py-3 font-medium">Kategori</th>
                  <th scope="col" className="px-4 py-3 font-medium">Satuan</th>
                  <th scope="col" className="px-4 py-3 font-medium">Harga</th>
                  <th scope="col" className="px-4 py-3 font-medium">Batas Bawah</th>
                  <th scope="col" className="px-4 py-3 font-medium">Status</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-outline-variant">
                {visibleRows.map((row) => (
                  <tr key={row.rule_id}>
                    <td className="px-4 py-3">
                      <Link
                        to={`/pelanggan/${row.customer_id}`}
                        className="min-h-11 font-semibold text-primary underline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
                      >
                        {row.customer_name}
                      </Link>
                    </td>
                    <td className="px-4 py-3">{row.customer_category}</td>
                    <td className="px-4 py-3">{row.unit_code}</td>
                    <td className="px-4 py-3 font-semibold tabular-nums">
                      {formatRupiah(row.price)}
                      {below(row) ? <div className="mt-1"><StatusBadge kind="warning">Harga di bawah modal</StatusBadge></div> : null}
                    </td>
                    <td className="px-4 py-3 tabular-nums">
                      {floor(row) ? formatRupiah(floor(row)!) : "—"}
                    </td>
                    <td className="px-4 py-3">
                      <StatusBadge kind={row.is_active ? "success" : "neutral"}>
                        {row.is_active ? "Aktif" : "Nonaktif"}
                      </StatusBadge>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}
      {cost.reference_cost === null ? (
        <p className="text-sm text-on-surface-variant">
          HPP referensi belum ditetapkan; batas bawah dan lencana harga tidak tersedia.
        </p>
      ) : null}
    </section>
  );
}
