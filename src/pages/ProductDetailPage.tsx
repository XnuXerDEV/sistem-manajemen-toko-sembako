import { lazy, Suspense, useEffect, useMemo, useState, type FormEvent } from "react";
import { useNavigate, useParams } from "react-router-dom";
import { ArrowLeft, Pencil, Plus, Trash2 } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Modal } from "../components/ui/Modal";
import { SelectField, TextField, TextareaField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  getProduct,
  getProductConversions,
  getProductLookups,
  ProductServiceError,
  removeProductConversion,
  setProductConversion,
  type Category,
  type Product,
  type ProductConversion,
  type Unit,
} from "../services/productService";
import { formatQuantity } from "../utils/formatters";
import {
  CategoryManagerDialog,
  UnitManagerDialog,
} from "./CatalogManagerDialogs";
import { ProductFormDialog } from "./ProductFormDialog";
import {
  ProductCostPanel,
  ProductPriceHistoryPanel,
  ProductPricesPanel,
} from "./ProductPricingPanels";

type DetailTab = "units" | "prices" | "cost" | "special" | "history";
type ManagerKind = "categories" | "units" | null;
const ProductCustomerPricesPanel = lazy(async () => ({
  default: (await import("./CustomerSpecialPricePanels"))
    .ProductCustomerPricesPanel,
}));

function message(error: unknown, fallback: string): string {
  return error instanceof ProductServiceError ? error.message : fallback;
}

export function ProductDetailPage() {
  const { productId } = useParams<{ productId: string }>();
  const navigate = useNavigate();
  const { user } = useAuth();
  const canWrite = user?.role === "ADMIN";
  const readOnly = user?.role === "OWNER";
  const [product, setProduct] = useState<Product | null>(null);
  const [categories, setCategories] = useState<Category[]>([]);
  const [units, setUnits] = useState<Unit[]>([]);
  const [conversions, setConversions] = useState<ProductConversion[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [reloadToken, setReloadToken] = useState(0);
  const [tab, setTab] = useState<DetailTab>("units");
  const [notice, setNotice] = useState<string | null>(null);
  const [formOpen, setFormOpen] = useState(false);
  const [manager, setManager] = useState<ManagerKind>(null);
  const [resumeForm, setResumeForm] = useState(false);
  const [conversionOpen, setConversionOpen] = useState(false);
  const [editingConversion, setEditingConversion] =
    useState<ProductConversion | null>(null);
  const [conversionUnitId, setConversionUnitId] = useState("");
  const [factor, setFactor] = useState("");
  const [reason, setReason] = useState("");
  const [conversionError, setConversionError] = useState<string | null>(null);
  const [reasonError, setReasonError] = useState<string | null>(null);
  const [savingConversion, setSavingConversion] = useState(false);
  const [removeTarget, setRemoveTarget] = useState<ProductConversion | null>(
    null,
  );
  const [removeReason, setRemoveReason] = useState("");
  const [removeError, setRemoveError] = useState<string | null>(null);
  const [reasonRemoveError, setReasonRemoveError] = useState<string | null>(
    null,
  );
  const [removing, setRemoving] = useState(false);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    if (!productId) {
      setError("Produk tidak ditemukan.");
      setLoading(false);
      return;
    }

    void Promise.all([
      getProduct(productId),
      getProductLookups(),
      getProductConversions(productId),
    ])
      .then(([loadedProduct, lookups, loadedConversions]) => {
        if (!active) return;
        setProduct(loadedProduct);
        setCategories(lookups.categories);
        setUnits(lookups.units);
        setConversions(loadedConversions);
      })
      .catch((loadError: unknown) => {
        if (active) setError(message(loadError, "Gagal memuat detail produk."));
      })
      .finally(() => {
        if (active) setLoading(false);
      });

    return () => {
      active = false;
    };
  }, [productId, reloadToken]);

  const category = useMemo(
    () => categories.find((item) => item.id === product?.category_id),
    [categories, product?.category_id],
  );
  const baseUnit = useMemo(
    () => units.find((item) => item.id === product?.base_unit_id),
    [units, product?.base_unit_id],
  );
  const unitById = useMemo(
    () => new Map(units.map((unit) => [unit.id, unit])),
    [units],
  );
  const conversionUnit = unitById.get(conversionUnitId);
  const availableUnits = units.filter(
    (unit) =>
      unit.is_active &&
      unit.id !== product?.base_unit_id &&
      !conversions.some((conversion) => conversion.unit_id === unit.id),
  );

  const openNewConversion = () => {
    setEditingConversion(null);
    setConversionUnitId(availableUnits[0]?.id ?? "");
    setFactor("");
    setReason("");
    setConversionError(null);
    setReasonError(null);
    setConversionOpen(true);
  };

  const openEditConversion = (conversion: ProductConversion) => {
    setEditingConversion(conversion);
    setConversionUnitId(conversion.unit_id);
    setFactor(String(conversion.factor_to_base));
    setReason("");
    setConversionError(null);
    setReasonError(null);
    setConversionOpen(true);
  };

  const saveConversion = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (!productId) return;
    if (!reason.trim()) {
      setReasonError("Alasan perubahan wajib diisi.");
      return;
    }
    if (!conversionUnitId) {
      setConversionError("Pilih satuan untuk konversi.");
      return;
    }
    if (!factor.trim()) {
      setConversionError("Faktor konversi wajib diisi.");
      return;
    }
    setReasonError(null);
    setConversionError(null);
    setSavingConversion(true);
    try {
      await setProductConversion({
        productId,
        unitId: conversionUnitId,
        factorToBase: factor,
        reason,
      });
      setConversionOpen(false);
      setNotice("Konversi satuan tersimpan.");
      setReloadToken((current) => current + 1);
    } catch (saveError) {
      setConversionError(
        message(saveError, "Gagal menyimpan konversi satuan."),
      );
    } finally {
      setSavingConversion(false);
    }
  };

  const confirmRemove = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (!productId || !removeTarget) return;
    if (!removeReason.trim()) {
      setReasonRemoveError("Alasan penghapusan wajib diisi.");
      return;
    }
    setReasonRemoveError(null);
    setRemoveError(null);
    setRemoving(true);
    try {
      await removeProductConversion({
        productId,
        unitId: removeTarget.unit_id,
        reason: removeReason,
      });
      setRemoveTarget(null);
      setNotice("Konversi satuan dihapus.");
      setReloadToken((current) => current + 1);
    } catch (removeFailure) {
      setRemoveError(
        message(removeFailure, "Gagal menghapus konversi satuan."),
      );
    } finally {
      setRemoving(false);
    }
  };

  const openManager = (kind: Exclude<ManagerKind, null>) => {
    setResumeForm(true);
    setFormOpen(false);
    setManager(kind);
  };

  const closeManager = () => {
    setManager(null);
    if (resumeForm) {
      setFormOpen(true);
      setResumeForm(false);
    }
  };

  const reloadLookups = async () => {
    const lookups = await getProductLookups();
    setCategories(lookups.categories);
    setUnits(lookups.units);
  };

  const onProductSaved = () => {
    setFormOpen(false);
    setNotice("Perubahan produk tersimpan.");
    setReloadToken((current) => current + 1);
  };

  if (loading) {
    return (
      <div className="mx-auto max-w-5xl space-y-4" role="status">
        <Skeleton className="h-10 w-2/3" />
        <Skeleton className="h-16 w-full" />
        <Skeleton className="h-48 w-full" />
      </div>
    );
  }

  if (error || !product) {
    return (
      <ErrorState
        description={error ?? "Produk tidak ditemukan."}
        onRetry={() => setReloadToken((current) => current + 1)}
      />
    );
  }

  const roleLabels = [
    product.purchase_unit_id === product.base_unit_id && "Satuan beli",
    product.sale_unit_id === product.base_unit_id && "Satuan jual",
  ].filter((label): label is string => Boolean(label));

  return (
    <section className="mx-auto max-w-5xl space-y-5" aria-labelledby="product-detail-title">
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div className="flex min-w-0 items-start gap-3">
          <Button
            variant="icon"
            icon={<ArrowLeft aria-hidden="true" size={20} />}
            iconOnly
            aria-label="Kembali ke daftar produk"
            onClick={() => navigate("/produk")}
          />
          <div className="min-w-0">
            <div className="flex flex-wrap items-center gap-2">
              <span className="rounded-sm bg-surface-container px-2 py-1 font-mono text-xs text-on-surface-variant">
                {product.sku}
              </span>
              <h1
                id="product-detail-title"
                className="text-xl font-semibold text-on-surface sm:text-2xl"
              >
                {product.name}
              </h1>
              {readOnly ? (
                <StatusBadge kind="neutral">Hanya baca</StatusBadge>
              ) : null}
            </div>
            <p className="mt-2 text-sm text-on-surface-variant">
              Kategori: {category?.name ?? "—"} · Satuan dasar:{" "}
              {baseUnit?.name ?? "—"}
            </p>
          </div>
        </div>
        {canWrite ? (
          <Button
            variant="tonal"
            icon={<Pencil aria-hidden="true" size={17} />}
            onClick={() => setFormOpen(true)}
          >
            Ubah Produk
          </Button>
        ) : null}
      </div>

      {notice ? (
        <p
          role="status"
          className="rounded-sm bg-success-container px-4 py-3 text-sm text-on-success-container"
        >
          {notice}
        </p>
      ) : null}

      <div
        role="tablist"
        aria-label="Detail produk"
        className="flex gap-2 overflow-x-auto border-b border-outline-variant"
      >
        <button
          type="button"
          role="tab"
          aria-selected={tab === "units"}
          onClick={() => setTab("units")}
          className={`min-h-11 shrink-0 border-b-2 px-3 text-sm font-semibold ${tab === "units" ? "border-primary text-primary" : "border-transparent text-on-surface-variant"}`}
        >
          Satuan dan Konversi
        </button>
        {([
          ["prices", "Harga", false],
          ["cost", "HPP Referensi", false],
          ["special", "Harga Khusus", false],
          ["history", "Riwayat", false],
        ] as const).map(([value, label, disabled]) => (
          <button
            key={value}
            type="button"
            role="tab"
            aria-selected={tab === value}
            disabled={disabled}
            onClick={() => {
              if (!disabled) setTab(value);
            }}
            className={`min-h-11 shrink-0 border-b-2 px-3 text-sm ${disabled ? "cursor-not-allowed border-transparent text-on-surface-variant opacity-60" : tab === value ? "border-primary font-semibold text-primary" : "border-transparent text-on-surface-variant"}`}
          >
            {label}{disabled ? " · Segera hadir" : ""}
          </button>
        ))}
      </div>

      {tab === "units" ? (
        <section
          role="tabpanel"
          aria-label="Satuan dan Konversi"
          className="space-y-4"
        >
          <div className="flex flex-wrap items-center justify-between gap-3">
            <div>
              <h2 className="text-lg font-semibold text-on-surface">
                Daftar satuan
              </h2>
              <p className="mt-1 text-sm text-on-surface-variant">
                Faktor menunjukkan jumlah {baseUnit?.name ?? "satuan dasar"}.
              </p>
            </div>
            {canWrite ? (
              <Button
                icon={<Plus aria-hidden="true" size={18} />}
                onClick={openNewConversion}
                disabled={!availableUnits.length}
              >
                Tambah Satuan
              </Button>
            ) : null}
          </div>
          <Card className="overflow-x-auto p-0">
            <table className="w-full border-collapse text-left text-sm">
              <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                <tr>
                  <th scope="col" className="px-4 py-3 font-medium">Satuan</th>
                  <th scope="col" className="px-4 py-3 font-medium">Konversi ke satuan dasar</th>
                  <th scope="col" className="px-4 py-3 font-medium">Peran satuan</th>
                  {canWrite ? (
                    <th scope="col" className="px-4 py-3 text-right font-medium">Aksi</th>
                  ) : null}
                </tr>
              </thead>
              <tbody className="divide-y divide-outline-variant">
                <tr>
                  <td className="px-4 py-3 font-medium">
                    {baseUnit?.name ?? "Satuan dasar"}{" "}
                    <span className="text-on-surface-variant">(Dasar)</span>
                  </td>
                  <td className="px-4 py-3 tabular-nums">
                    {formatQuantity("1", baseUnit?.name)}
                  </td>
                  <td className="px-4 py-3">
                    {roleLabels.length ? roleLabels.join(" · ") : "Satuan dasar"}
                  </td>
                  {canWrite ? <td className="px-4 py-3 text-right">—</td> : null}
                </tr>
                {conversions.map((conversion) => {
                  const unit = unitById.get(conversion.unit_id);
                  const labels = [
                    product.purchase_unit_id === conversion.unit_id
                      ? "Satuan beli"
                      : null,
                    product.sale_unit_id === conversion.unit_id
                      ? "Satuan jual"
                      : null,
                  ].filter(Boolean);
                  return (
                    <tr key={conversion.id}>
                      <td className="px-4 py-3 font-medium">
                        {unit?.name ?? "Satuan tidak ditemukan"}
                      </td>
                      <td className="px-4 py-3 tabular-nums">
                        {formatQuantity(
                          String(conversion.factor_to_base),
                          baseUnit?.name,
                        )}
                      </td>
                      <td className="px-4 py-3 text-on-surface-variant">
                        {labels.length ? labels.join(" · ") : "Konversi tambahan"}
                      </td>
                      {canWrite ? (
                        <td className="px-4 py-2">
                          <div className="flex justify-end gap-2">
                            <Button
                              variant="outlined"
                              onClick={() => openEditConversion(conversion)}
                            >
                              Ubah
                            </Button>
                            <Button
                              variant="danger"
                              icon={<Trash2 aria-hidden="true" size={16} />}
                              onClick={() => {
                                setRemoveTarget(conversion);
                                setRemoveReason("");
                                setRemoveError(null);
                                setReasonRemoveError(null);
                              }}
                            >
                              Hapus
                            </Button>
                          </div>
                        </td>
                      ) : null}
                    </tr>
                  );
                })}
              </tbody>
            </table>
            {!conversions.length ? (
              <EmptyState
                title="Belum ada satuan tambahan"
                description="Satuan dasar produk sudah tersedia. Tambahkan konversi bila produk dijual atau dibeli dalam kemasan lain."
              />
            ) : null}
          </Card>
        </section>
      ) : null}
      {tab === "prices" ? (
        <section role="tabpanel" aria-label="Harga">
          <ProductPricesPanel
            product={product}
            units={units}
            conversions={conversions}
            canWrite={canWrite}
            onGoCost={() => setTab("cost")}
          />
        </section>
      ) : null}
      {tab === "cost" ? (
        <section role="tabpanel" aria-label="HPP Referensi">
          <ProductCostPanel
            product={product}
            units={units}
            conversions={conversions}
            canWrite={canWrite}
            onGoPrices={() => setTab("prices")}
          />
        </section>
      ) : null}
      {tab === "special" ? (
        <section role="tabpanel" aria-label="Harga Khusus">
          <Suspense fallback={<div role="status" aria-label="Memuat harga khusus" className="space-y-3"><Skeleton className="h-14 w-full" /><Skeleton className="h-28 w-full" /></div>}>
            <ProductCustomerPricesPanel
              product={product}
              conversions={conversions}
            />
          </Suspense>
        </section>
      ) : null}
      {tab === "history" ? (
        <section role="tabpanel" aria-label="Riwayat Harga">
          <ProductPriceHistoryPanel
            product={product}
            units={units}
            conversions={conversions}
            canWrite={canWrite}
          />
        </section>
      ) : null}

      <ProductFormDialog
        open={formOpen}
        productId={product.id}
        categories={categories}
        units={units}
        canWrite={canWrite}
        onClose={() => setFormOpen(false)}
        onSaved={onProductSaved}
        onManageCategories={() => openManager("categories")}
        onManageUnits={() => openManager("units")}
      />
      <CategoryManagerDialog
        open={manager === "categories"}
        categories={categories}
        units={units}
        canWrite={canWrite}
        onClose={closeManager}
        onSaved={reloadLookups}
      />
      <UnitManagerDialog
        open={manager === "units"}
        categories={categories}
        units={units}
        canWrite={canWrite}
        onClose={closeManager}
        onSaved={reloadLookups}
      />
      <Modal
        open={conversionOpen}
        onClose={() => {
          if (!savingConversion) setConversionOpen(false);
        }}
        title={editingConversion ? "Ubah konversi satuan" : "Tambah konversi satuan"}
        description={`Masukkan faktor terhadap ${baseUnit?.name ?? "satuan dasar"} dan alasan perubahan.`}
      >
        <form onSubmit={saveConversion} className="space-y-4">
          {conversionError ? (
            <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
              {conversionError}
            </p>
          ) : null}
          <SelectField
            label="Satuan"
            value={conversionUnitId}
            disabled={Boolean(editingConversion)}
            onChange={(event) => setConversionUnitId(event.target.value)}
          >
            <option value="">Pilih satuan</option>
            {(editingConversion
              ? [unitById.get(editingConversion.unit_id)].filter(
                  (unit): unit is Unit => Boolean(unit),
                )
              : availableUnits
            ).map((unit) => (
              <option key={unit.id} value={unit.id}>
                {unit.name} ({unit.code})
              </option>
            ))}
          </SelectField>
          <TextField
            label={`Faktor ke ${baseUnit?.name ?? "satuan dasar"}`}
            type="number"
            min="0"
            step="any"
            required
            inputMode="decimal"
            value={factor}
            onChange={(event) => setFactor(event.target.value)}
            helperText={`Isi berapa ${baseUnit?.name ?? "satuan dasar"} dalam 1 ${conversionUnit?.name ?? "satuan yang dipilih"}. Contoh: bila 1 ${conversionUnit?.name ?? "satuan yang dipilih"} = 0,001 ${baseUnit?.name ?? "satuan dasar"}, isi 0,001.`}
          />
          <TextareaField
            label="Alasan perubahan (wajib)"
            required
            value={reason}
            error={reasonError ?? undefined}
            onChange={(event) => {
              setReason(event.target.value);
              if (event.target.value.trim()) setReasonError(null);
            }}
          />
          <div className="flex justify-end gap-3">
            <Button
              variant="outlined"
              type="button"
              disabled={savingConversion}
              onClick={() => setConversionOpen(false)}
            >
              Batal
            </Button>
            <Button type="submit" disabled={savingConversion}>
              {savingConversion ? "Menyimpan..." : "Simpan Konversi"}
            </Button>
          </div>
        </form>
      </Modal>
      <Modal
        open={removeTarget !== null}
        onClose={() => {
          if (!removing) setRemoveTarget(null);
        }}
        title="Tidak Bisa Menghapus Satuan"
        description="Hapus konversi satuan hanya jika tidak digunakan produk, harga, atau harga khusus."
        variant="warning"
      >
        <form onSubmit={confirmRemove} className="space-y-4">
          <p className="text-sm font-semibold text-on-surface">
            {unitById.get(removeTarget?.unit_id ?? "")?.name}
          </p>
          {removeError ? (
            <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
              {removeError}
            </p>
          ) : null}
          <TextareaField
            label="Alasan penghapusan (wajib)"
            required
            value={removeReason}
            error={reasonRemoveError ?? undefined}
            onChange={(event) => {
              setRemoveReason(event.target.value);
              if (event.target.value.trim()) setReasonRemoveError(null);
            }}
          />
          <div className="flex justify-end gap-3">
            <Button
              variant="outlined"
              type="button"
              disabled={removing}
              onClick={() => setRemoveTarget(null)}
            >
              Batal
            </Button>
            <Button variant="danger" type="submit" disabled={removing}>
              {removing ? "Menghapus..." : "Hapus Konversi"}
            </Button>
          </div>
        </form>
      </Modal>
    </section>
  );
}
