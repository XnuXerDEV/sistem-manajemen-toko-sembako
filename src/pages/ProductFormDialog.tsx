import { useEffect, useState, type FormEvent } from "react";
import { Plus } from "lucide-react";
import { Button } from "../components/ui/Button";
import { Chip } from "../components/ui/Chip";
import { Modal } from "../components/ui/Modal";
import { SelectField, TextField } from "../components/ui/FormFields";
import {
  addProductAlias,
  getProduct,
  getProductAliases,
  ProductServiceError,
  removeProductAlias,
  updateProduct,
  createProduct,
  type Category,
  type Product,
  type ProductAlias,
  type Unit,
} from "../services/productService";

interface ProductFormDialogProps {
  open: boolean;
  productId: string | null;
  categories: Category[];
  units: Unit[];
  canWrite: boolean;
  onClose: () => void;
  onSaved: (product: Product, created: boolean) => void;
  onManageCategories: () => void;
  onManageUnits: () => void;
}

interface ProductForm {
  name: string;
  categoryId: string;
  baseUnitId: string;
  purchaseUnitId: string;
  saleUnitId: string;
  minStock: string;
  isActive: boolean;
}

const EMPTY_FORM: ProductForm = {
  name: "",
  categoryId: "",
  baseUnitId: "",
  purchaseUnitId: "",
  saleUnitId: "",
  minStock: "0",
  isActive: true,
};

function errorMessage(error: unknown, fallback: string): string {
  return error instanceof ProductServiceError ? error.message : fallback;
}

export function ProductFormDialog({
  open,
  productId,
  categories,
  units,
  canWrite,
  onClose,
  onSaved,
  onManageCategories,
  onManageUnits,
}: ProductFormDialogProps) {
  const [form, setForm] = useState<ProductForm>(EMPTY_FORM);
  const [sku, setSku] = useState("");
  const [aliases, setAliases] = useState<ProductAlias[]>([]);
  const [aliasInput, setAliasInput] = useState("");
  const [aliasError, setAliasError] = useState<string | null>(null);
  const [fieldErrors, setFieldErrors] = useState<Record<string, string>>({});
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);
  const [saving, setSaving] = useState(false);
  const [wasActive, setWasActive] = useState(false);
  const [confirmDeactivate, setConfirmDeactivate] = useState(false);

  useEffect(() => {
    if (!open) return;
    let active = true;
    setForm(EMPTY_FORM);
    setSku("");
    setAliases([]);
    setWasActive(false);
    setAliasInput("");
    setAliasError(null);
    setFieldErrors({});
    setError(null);
    setConfirmDeactivate(false);
    if (!productId) {
      setLoading(false);
      return () => {
        active = false;
      };
    }

    setLoading(true);
    void Promise.all([getProduct(productId), getProductAliases(productId)])
      .then(([product, productAliases]) => {
        if (!active) return;
        setSku(product.sku);
        setAliases(productAliases);
        setWasActive(product.is_active);
        setForm({
          name: product.name,
          categoryId: product.category_id,
          baseUnitId: product.base_unit_id,
          purchaseUnitId: product.purchase_unit_id,
          saleUnitId: product.sale_unit_id,
          minStock: String(product.min_stock),
          isActive: product.is_active,
        });
      })
      .catch((loadError: unknown) => {
        if (active) {
          setError(errorMessage(loadError, "Gagal memuat data produk."));
        }
      })
      .finally(() => {
        if (active) setLoading(false);
      });

    return () => {
      active = false;
    };
  }, [open, productId]);

  const validate = (): boolean => {
    const errors: Record<string, string> = {};
    if (!form.name.trim()) errors.name = "Nama produk wajib diisi.";
    if (!form.categoryId) errors.categoryId = "Pilih kategori produk.";
    if (!form.baseUnitId) errors.baseUnitId = "Pilih satuan dasar.";
    if (!form.purchaseUnitId) errors.purchaseUnitId = "Pilih satuan beli.";
    if (!form.saleUnitId) errors.saleUnitId = "Pilih satuan jual.";
    if (!/^\d+(?:\.\d+)?$/.test(form.minStock)) {
      errors.minStock = "Stok minimum harus angka nol atau lebih.";
    } else {
      const baseUnit = units.find((unit) => unit.id === form.baseUnitId);
      const decimal = form.minStock.split(".")[1] ?? "";
      if (
        baseUnit &&
        !baseUnit.allow_fraction &&
        /[1-9]/.test(decimal)
      ) {
        errors.minStock =
          "Satuan dasar ini tidak mengizinkan stok minimum pecahan.";
      }
    }
    setFieldErrors(errors);
    return Object.keys(errors).length === 0;
  };

  const save = async () => {
    if (!canWrite || !validate()) return;
    setSaving(true);
    setError(null);
    try {
      const input = {
        name: form.name,
        categoryId: form.categoryId,
        baseUnitId: form.baseUnitId,
        purchaseUnitId: form.purchaseUnitId,
        saleUnitId: form.saleUnitId,
        minStock: form.minStock,
      };
      const product = productId
        ? await updateProduct(productId, { ...input, isActive: form.isActive })
        : await createProduct(input);
      onSaved(product, !productId);
    } catch (saveError) {
      setError(errorMessage(saveError, "Gagal menyimpan produk."));
    } finally {
      setSaving(false);
    }
  };

  const submit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (!canWrite || !validate()) return;
    if (productId && wasActive && !form.isActive) {
      setConfirmDeactivate(true);
      return;
    }
    void save();
  };

  const addAlias = async () => {
    if (!productId || !canWrite || !aliasInput.trim()) {
      setAliasError("Alias wajib diisi.");
      return;
    }
    setAliasError(null);
    try {
      await addProductAlias(productId, aliasInput);
      setAliases(await getProductAliases(productId));
      setAliasInput("");
    } catch (aliasAddError) {
      setAliasError(errorMessage(aliasAddError, "Gagal menambahkan alias."));
    }
  };

  const deleteAlias = async (aliasId: string) => {
    if (!canWrite || !productId) return;
    setAliasError(null);
    try {
      await removeProductAlias(aliasId);
      setAliases(await getProductAliases(productId));
    } catch (aliasDeleteError) {
      setAliasError(errorMessage(aliasDeleteError, "Gagal menghapus alias."));
    }
  };

  return (
    <Modal
      open={open}
      onClose={() => {
        if (!saving) onClose();
      }}
      title={
        confirmDeactivate
          ? "Nonaktifkan produk?"
          : productId
            ? "Ubah Produk"
            : "Tambah Produk"
      }
      description={
        confirmDeactivate
          ? "Produk tidak lagi tersedia untuk transaksi baru."
          : undefined
      }
      variant={confirmDeactivate ? "warning" : "standard"}
    >
      {confirmDeactivate ? (
        <div className="space-y-5">
          <p className="text-sm leading-6 text-on-surface-variant">
            Anda dapat mengaktifkannya kembali nanti. Lanjutkan menonaktifkan
            produk ini?
          </p>
          {error ? (
            <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
              {error}
            </p>
          ) : null}
          <div className="flex flex-wrap justify-end gap-3">
            <Button
              variant="outlined"
              disabled={saving}
              onClick={() => setConfirmDeactivate(false)}
            >
              Kembali
            </Button>
            <Button variant="danger" disabled={saving} onClick={() => void save()}>
              {saving ? "Menyimpan..." : "Ya, nonaktifkan"}
            </Button>
          </div>
        </div>
      ) : loading ? (
        <p role="status" className="py-8 text-sm text-on-surface-variant">
          Memuat data produk...
        </p>
      ) : (
        <form onSubmit={submit} className="space-y-4">
          <div className="max-h-[calc(100dvh-13rem)] space-y-4 overflow-y-auto pr-1">
            {error ? (
              <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
                {error}
              </p>
            ) : null}
            <TextField
              label="Nama produk"
              autoComplete="off"
              required
              value={form.name}
              error={fieldErrors.name}
              onChange={(event) =>
                setForm((current) => ({ ...current, name: event.target.value }))
              }
            />
            {productId ? (
              <TextField
                label="SKU"
                value={sku}
                readOnly
                className="font-mono"
                helperText="SKU dibuat sistem dan tidak dapat diubah."
              />
            ) : (
              <p className="rounded-sm bg-surface-container-low px-3 py-3 text-sm text-on-surface-variant">
                SKU: <span className="font-semibold text-on-surface">Dibuat otomatis</span>
              </p>
            )}

            <div className="space-y-2">
              <SelectField
                label="Kategori"
                value={form.categoryId}
                error={fieldErrors.categoryId}
                onChange={(event) =>
                  setForm((current) => ({
                    ...current,
                    categoryId: event.target.value,
                  }))
                }
              >
                <option value="">Pilih kategori</option>
                {categories.map((category) => (
                  <option key={category.id} value={category.id}>
                    {category.parent_id ? "— " : ""}
                    {category.name}
                    {!category.is_active ? " (Nonaktif)" : ""}
                  </option>
                ))}
              </SelectField>
              {canWrite ? (
                <button
                  type="button"
                  className="min-h-11 text-sm font-semibold text-primary underline-offset-2 hover:underline"
                  onClick={onManageCategories}
                >
                  Tambah kategori
                </button>
              ) : null}
            </div>

            <div className="grid gap-4 sm:grid-cols-2">
              <div className="space-y-2">
                <SelectField
                  label="Satuan dasar"
                  value={form.baseUnitId}
                  error={fieldErrors.baseUnitId}
                  onChange={(event) =>
                    setForm((current) => ({
                      ...current,
                      baseUnitId: event.target.value,
                    }))
                  }
                >
                  <option value="">Pilih satuan</option>
                  {units.map((unit) => (
                    <option key={unit.id} value={unit.id}>
                      {unit.name} {!unit.is_active ? "(Nonaktif)" : ""}
                    </option>
                  ))}
                </SelectField>
              </div>
              <div className="space-y-2">
                <SelectField
                  label="Satuan beli"
                  value={form.purchaseUnitId}
                  error={fieldErrors.purchaseUnitId}
                  onChange={(event) =>
                    setForm((current) => ({
                      ...current,
                      purchaseUnitId: event.target.value,
                    }))
                  }
                >
                  <option value="">Pilih satuan</option>
                  {units.map((unit) => (
                    <option key={unit.id} value={unit.id}>
                      {unit.name} {!unit.is_active ? "(Nonaktif)" : ""}
                    </option>
                  ))}
                </SelectField>
              </div>
              <div className="space-y-2">
                <SelectField
                  label="Satuan jual"
                  value={form.saleUnitId}
                  error={fieldErrors.saleUnitId}
                  onChange={(event) =>
                    setForm((current) => ({
                      ...current,
                      saleUnitId: event.target.value,
                    }))
                  }
                >
                  <option value="">Pilih satuan</option>
                  {units.map((unit) => (
                    <option key={unit.id} value={unit.id}>
                      {unit.name} {!unit.is_active ? "(Nonaktif)" : ""}
                    </option>
                  ))}
                </SelectField>
              </div>
              <div>
                <TextField
                  label="Stok minimum"
                  type="number"
                  min="0"
                  step="any"
                  inputMode="decimal"
                  value={form.minStock}
                  error={fieldErrors.minStock}
                  onChange={(event) =>
                    setForm((current) => ({
                      ...current,
                      minStock: event.target.value,
                    }))
                  }
                />
              </div>
            </div>
            {canWrite ? (
              <button
                type="button"
                className="min-h-11 text-sm font-semibold text-primary underline-offset-2 hover:underline"
                onClick={onManageUnits}
              >
                Tambah satuan
              </button>
            ) : null}

            {productId ? (
              <>
                <SelectField
                  label="Status"
                  value={form.isActive ? "active" : "inactive"}
                  onChange={(event) =>
                    setForm((current) => ({
                      ...current,
                      isActive: event.target.value === "active",
                    }))
                  }
                >
                  <option value="active">Aktif</option>
                  <option value="inactive">Nonaktif</option>
                </SelectField>
                <section aria-label="Alias pencarian" className="space-y-3">
                  <h3 className="text-sm font-semibold text-on-surface">
                    Alias pencarian
                  </h3>
                  {aliases.length ? (
                    <div className="flex flex-wrap gap-2">
                      {aliases.map((alias) => (
                        canWrite ? (
                          <Chip
                            key={alias.id}
                            variant="input"
                            removeLabel={`Hapus alias ${alias.alias}`}
                            onRemove={() => void deleteAlias(alias.id)}
                          >
                            {alias.alias}
                          </Chip>
                        ) : (
                          <span
                            key={alias.id}
                            className="inline-flex min-h-11 items-center rounded-full bg-secondary-container px-3 text-sm text-on-secondary-container"
                          >
                            {alias.alias}
                          </span>
                        )
                      ))}
                    </div>
                  ) : (
                    <p className="text-sm text-on-surface-variant">
                      Belum ada alias untuk produk ini.
                    </p>
                  )}
                  {canWrite ? (
                    <div className="flex items-end gap-2">
                      <TextField
                        label="Tambah alias"
                        value={aliasInput}
                        onChange={(event) => setAliasInput(event.target.value)}
                        onKeyDown={(event) => {
                          if (event.key === "Enter") {
                            event.preventDefault();
                            void addAlias();
                          }
                        }}
                      />
                      <Button
                        type="button"
                        variant="outlined"
                        icon={<Plus aria-hidden="true" size={18} />}
                        iconOnly
                        aria-label="Tambah alias"
                        onClick={() => void addAlias()}
                      />
                    </div>
                  ) : null}
                  {aliasError ? (
                    <p role="alert" className="text-sm text-error">
                      {aliasError}
                    </p>
                  ) : null}
                </section>
              </>
            ) : null}
          </div>

          <footer className="flex flex-wrap justify-end gap-3 border-t border-outline-variant pt-4">
            <Button
              variant="outlined"
              type="button"
              disabled={saving}
              onClick={onClose}
            >
              Batal
            </Button>
            {canWrite ? (
              <Button type="submit" disabled={saving}>
                {saving ? "Menyimpan..." : "Simpan Produk"}
              </Button>
            ) : null}
          </footer>
        </form>
      )}
    </Modal>
  );
}
