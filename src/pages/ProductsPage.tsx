import { useEffect, useMemo, useState } from "react";
import { Link } from "react-router-dom";
import { Eye, PackagePlus, Pencil, Tags, Ruler, X } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { Chip } from "../components/ui/Chip";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Modal } from "../components/ui/Modal";
import { SearchBar } from "../components/ui/SearchBar";
import { SelectField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  getProductLookups,
  listProductMaster,
  ProductServiceError,
  setProductActive,
  type Category,
  type Product,
  type ProductListStatus,
  type ProductMasterItem,
  type Unit,
} from "../services/productService";
import { formatRupiah } from "../utils/formatters";
import {
  CategoryManagerDialog,
  UnitManagerDialog,
} from "./CatalogManagerDialogs";
import { ProductFormDialog } from "./ProductFormDialog";

type ManagerKind = "categories" | "units" | null;
type ProductStatus = "active" | "inactive" | "all";

const STATUS_TO_RPC: Record<ProductStatus, ProductListStatus> = {
  active: "ACTIVE",
  inactive: "INACTIVE",
  all: "ALL",
};
const PAGE_SIZE = 50;

function message(error: unknown, fallback: string): string {
  return error instanceof ProductServiceError ? error.message : fallback;
}

function ProductCard({
  product,
  categoryName,
  unitName,
  canWrite,
  onEdit,
  onSetActive,
}: {
  product: ProductMasterItem;
  categoryName: string;
  unitName: string;
  canWrite: boolean;
  onEdit: () => void;
  onSetActive: () => void;
}) {
  return (
    <Card className="space-y-3 p-4">
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <h2 className="truncate font-semibold text-on-surface">{product.name}</h2>
          <p className="mt-1 font-mono text-xs text-on-surface-variant">
            {product.sku}
          </p>
        </div>
        <StatusBadge kind={product.is_active ? "success" : "neutral"}>
          {product.is_active ? "Aktif" : "Nonaktif"}
        </StatusBadge>
      </div>
      <p className="text-sm text-on-surface-variant">
        {categoryName} · {unitName}
      </p>
      <dl className="grid grid-cols-2 gap-3 border-t border-outline-variant pt-3 text-sm">
        <div>
          <dt className="text-xs text-on-surface-variant">Harga normal</dt>
          <dd className="mt-1 font-semibold tabular-nums">
            {product.normal_price !== null
              ? formatRupiah(product.normal_price)
              : "—"}
          </dd>
        </div>
        <div>
          <dt className="text-xs text-on-surface-variant">HPP referensi</dt>
          <dd className="mt-1 font-semibold tabular-nums">
            {product.reference_cost !== null
              ? formatRupiah(product.reference_cost)
              : "-"}
          </dd>
        </div>
      </dl>
      {product.price_below_cost ? (
        <StatusBadge kind="warning">Harga di bawah modal</StatusBadge>
      ) : null}
      <div className="flex flex-wrap gap-2 border-t border-outline-variant pt-2">
        <Link
          to={`/produk/${product.id}`}
          className="inline-flex min-h-11 flex-1 items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
        >
          <Eye aria-hidden="true" size={17} />
          Detail
        </Link>
        {canWrite ? (
          <>
            <Button
              variant="tonal"
              icon={<Pencil aria-hidden="true" size={17} />}
              onClick={onEdit}
              className="flex-1"
            >
              Ubah
            </Button>
            <Button
              variant={product.is_active ? "danger" : "outlined"}
              onClick={onSetActive}
              className="flex-1"
            >
              {product.is_active ? "Nonaktifkan" : "Aktifkan"}
            </Button>
          </>
        ) : null}
      </div>
    </Card>
  );
}

export function ProductsPage() {
  const { user } = useAuth();
  const canWrite = user?.role === "ADMIN";
  const readOnly = user?.role === "OWNER";
  const [categories, setCategories] = useState<Category[]>([]);
  const [units, setUnits] = useState<Unit[]>([]);
  const [lookupLoading, setLookupLoading] = useState(true);
  const [lookupError, setLookupError] = useState<string | null>(null);
  const [lookupReload, setLookupReload] = useState(0);
  const [products, setProducts] = useState<ProductMasterItem[]>([]);
  const [total, setTotal] = useState(0);
  const [loading, setLoading] = useState(true);
  const [listError, setListError] = useState<string | null>(null);
  const [search, setSearch] = useState("");
  const [debouncedSearch, setDebouncedSearch] = useState("");
  const [categoryId, setCategoryId] = useState<string | null>(null);
  const [status, setStatus] = useState<ProductStatus>("all");
  const [page, setPage] = useState<{ key: string; offset: number }>({
    key: "",
    offset: 0,
  });
  const [reloadList, setReloadList] = useState(0);
  const [formOpen, setFormOpen] = useState(false);
  const [editingProductId, setEditingProductId] = useState<string | null>(null);
  const [manager, setManager] = useState<ManagerKind>(null);
  const [resumeForm, setResumeForm] = useState(false);
  const [deactivating, setDeactivating] = useState<ProductMasterItem | null>(null);
  const [deactivateError, setDeactivateError] = useState<string | null>(null);
  const [deactivateLoading, setDeactivateLoading] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);
  const [activeError, setActiveError] = useState<string | null>(null);

  const filterKey = JSON.stringify([
    debouncedSearch.trim(),
    categoryId,
    status,
  ]);
  const pageOffset = page.key === filterKey ? page.offset : 0;
  const hasPrevious = pageOffset > 0;
  const canGoNext = pageOffset + products.length < total;

  useEffect(() => {
    const timer = window.setTimeout(
      () => setDebouncedSearch(search.trim()),
      300,
    );
    return () => window.clearTimeout(timer);
  }, [search]);

  useEffect(() => {
    let active = true;
    setLookupLoading(true);
    setLookupError(null);
    void getProductLookups()
      .then((lookups) => {
        if (!active) return;
        setCategories(lookups.categories);
        setUnits(lookups.units);
      })
      .catch((error: unknown) => {
        if (active) setLookupError(message(error, "Gagal memuat kategori dan satuan."));
      })
      .finally(() => {
        if (active) setLookupLoading(false);
      });
    return () => {
      active = false;
    };
  }, [lookupReload]);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setListError(null);
    void listProductMaster({
      search: debouncedSearch,
      categoryId,
      status: STATUS_TO_RPC[status],
      offset: pageOffset,
    })
      .then((result) => {
        if (active) {
          setProducts(result.items);
          setTotal(result.total);
        }
      })
      .catch((error: unknown) => {
        if (active) setListError(message(error, "Gagal memuat daftar produk."));
      })
      .finally(() => {
        if (active) setLoading(false);
      });

    return () => {
      active = false;
    };
  }, [
    categoryId,
    debouncedSearch,
    filterKey,
    pageOffset,
    reloadList,
    status,
  ]);

  const categoryNames = useMemo(
    () => new Map(categories.map((category) => [category.id, category.name])),
    [categories],
  );
  const unitNames = useMemo(
    () => new Map(units.map((unit) => [unit.id, unit.name])),
    [units],
  );

  const reload = () => setReloadList((current) => current + 1);
  const reloadFromFirstPage = () => {
    setPage({ key: filterKey, offset: 0 });
    reload();
  };
  const openNewProduct = () => {
    setEditingProductId(null);
    setFormOpen(true);
  };
  const openEditProduct = (productId: string) => {
    setEditingProductId(productId);
    setFormOpen(true);
  };

  const openManager = (kind: Exclude<ManagerKind, null>, fromForm = false) => {
    setResumeForm(fromForm);
    if (fromForm) setFormOpen(false);
    setManager(kind);
  };

  const closeManager = () => {
    setManager(null);
    if (resumeForm) {
      setFormOpen(true);
      setResumeForm(false);
    }
  };

  const saveProduct = (product: Product, created: boolean) => {
    setFormOpen(false);
    setNotice(
      created
        ? `Produk dibuat. SKU ${product.sku} dibuat otomatis.`
        : "Perubahan produk tersimpan.",
    );
    reloadFromFirstPage();
  };

  const confirmDeactivate = async () => {
    if (!deactivating) return;
    setDeactivateLoading(true);
    setDeactivateError(null);
    try {
      await setProductActive(deactivating.id, false);
      setDeactivating(null);
      setNotice("Produk dinonaktifkan.");
      reloadFromFirstPage();
    } catch (error) {
      setDeactivateError(message(error, "Gagal menonaktifkan produk."));
    } finally {
      setDeactivateLoading(false);
    }
  };

  const activateProduct = async (product: ProductMasterItem) => {
    setActiveError(null);
    try {
      await setProductActive(product.id, true);
      setNotice("Produk diaktifkan.");
      reloadFromFirstPage();
    } catch (error) {
      setActiveError(message(error, "Gagal mengaktifkan produk."));
    }
  };

  const nextPage = () => {
    if (pageOffset + products.length >= total) return;
    setPage({ key: filterKey, offset: pageOffset + PAGE_SIZE });
  };

  const previousPage = () => {
    setPage({
      key: filterKey,
      offset: Math.max(0, pageOffset - PAGE_SIZE),
    });
  };

  const handleStatusChange = (value: string) => {
    setStatus(value as ProductStatus);
    setPage({ key: "", offset: 0 });
  };

  const reloadLookups = async () => {
    const lookups = await getProductLookups();
    setCategories(lookups.categories);
    setUnits(lookups.units);
  };

  const categoryFilters = categories.filter((category) => category.is_active);

  return (
    <section className="mx-auto max-w-6xl space-y-5" aria-labelledby="products-title">
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div>
          <div className="flex flex-wrap items-center gap-3">
            <h1 id="products-title" className="text-2xl font-semibold text-on-surface">
              Produk
            </h1>
            {readOnly ? (
              <StatusBadge kind="neutral">Hanya baca</StatusBadge>
            ) : null}
          </div>
          <p className="mt-2 text-sm text-on-surface-variant">
            Kelola identitas, kategori, dan satuan produk.
          </p>
        </div>
        {canWrite ? (
          <div className="flex flex-wrap gap-2">
            <Button
              variant="outlined"
              icon={<Tags aria-hidden="true" size={18} />}
              onClick={() => openManager("categories")}
            >
              Kelola Kategori
            </Button>
            <Button
              variant="outlined"
              icon={<Ruler aria-hidden="true" size={18} />}
              onClick={() => openManager("units")}
            >
              Kelola Satuan
            </Button>
            <Button
              icon={<PackagePlus aria-hidden="true" size={18} />}
              onClick={openNewProduct}
            >
              Tambah Produk
            </Button>
          </div>
        ) : null}
      </div>

      {notice ? (
        <div
          role="status"
          className="flex items-center justify-between gap-3 rounded-sm bg-success-container px-4 py-3 text-sm text-on-success-container"
        >
          <span>{notice}</span>
          <button
            type="button"
            className="inline-flex size-11 shrink-0 items-center justify-center rounded-full hover:bg-surface-container-low"
            aria-label="Tutup pemberitahuan"
            onClick={() => setNotice(null)}
          >
            <X aria-hidden="true" size={17} />
          </button>
        </div>
      ) : null}
      {activeError ? (
        <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
          {activeError}
        </p>
      ) : null}

      <Card className="space-y-4 p-4 sm:p-5">
        <div className="grid gap-3 sm:grid-cols-[minmax(16rem,1fr)_12rem]">
          <SearchBar
            value={search}
            onChange={(value) => {
              setSearch(value);
              setPage({ key: "", offset: 0 });
            }}
            label="Cari produk berdasarkan nama, alias, atau SKU"
            placeholder="Cari nama, alias, atau SKU"
          />
          <SelectField
            label="Status produk"
            value={status}
            onChange={(event) => handleStatusChange(event.target.value)}
          >
            <option value="all">Semua status</option>
            <option value="active">Aktif</option>
            <option value="inactive">Nonaktif</option>
          </SelectField>
        </div>

        <div
          className="flex gap-2 overflow-x-auto pb-1"
          aria-label="Filter kategori"
        >
          <Chip
            selected={categoryId === null}
            onClick={() => {
              setCategoryId(null);
              setPage({ key: "", offset: 0 });
            }}
          >
            Semua kategori
          </Chip>
          {categoryFilters.map((category) => (
            <Chip
              key={category.id}
              selected={categoryId === category.id}
              onClick={() => {
                setCategoryId((current) =>
                  current === category.id ? null : category.id,
                );
                setPage({ key: "", offset: 0 });
              }}
              className="shrink-0"
            >
              {category.name}
            </Chip>
          ))}
        </div>
      </Card>

      {lookupError ? (
        <ErrorState
          description={lookupError}
          onRetry={() => setLookupReload((current) => current + 1)}
        />
      ) : lookupLoading || loading ? (
        <div className="space-y-3" role="status" aria-label="Memuat produk">
          <Skeleton className="h-14 w-full" />
          <Skeleton className="h-20 w-full" />
          <Skeleton className="h-20 w-full" />
          <Skeleton className="h-20 w-full" />
        </div>
      ) : listError ? (
        <ErrorState description={listError} onRetry={reload} />
      ) : products.length === 0 ? (
        <Card>
          <EmptyState
            title={search || categoryId || status !== "all" ? "Produk tidak ditemukan" : "Belum ada produk"}
            description={
              search || categoryId || status !== "all"
                ? "Coba ubah kata pencarian atau filter."
                : "Tambahkan produk pertama agar data toko dapat dikelola."
            }
            action={
              canWrite && !search && !categoryId && status === "all" ? (
                <Button onClick={openNewProduct}>Tambah Produk</Button>
              ) : null
            }
          />
        </Card>
      ) : (
        <>
          <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
            <table className="w-full border-collapse text-left text-sm">
              <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                <tr>
                  {[
                    "SKU",
                    "Nama",
                    "Kategori",
                    "Satuan dasar",
                    "Harga normal",
                    "HPP referensi",
                    "Status",
                    "Aksi",
                  ].map((heading) => (
                    <th key={heading} scope="col" className="px-4 py-3 font-medium">
                      {heading}
                    </th>
                  ))}
                </tr>
              </thead>
              <tbody className="divide-y divide-outline-variant">
                {products.map((product) => (
                  <tr key={product.id} className="hover:bg-surface-container-low">
                    <td className="whitespace-nowrap px-4 py-3 font-mono text-xs">
                      {product.sku}
                    </td>
                    <td className="px-4 py-3 font-medium">{product.name}</td>
                    <td className="px-4 py-3 text-on-surface-variant">
                      {categoryNames.get(product.category_id) ?? "—"}
                    </td>
                    <td className="px-4 py-3">
                      {unitNames.get(product.base_unit_id) ?? "—"}
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {product.normal_price !== null
                        ? formatRupiah(product.normal_price)
                        : "—"}
                    </td>
                    <td className="px-4 py-3 tabular-nums">
                      <div className="space-y-1">
                        <span>
                          {product.reference_cost !== null
                            ? formatRupiah(product.reference_cost)
                            : "-"}
                        </span>
                        {product.price_below_cost ? (
                          <StatusBadge kind="warning">
                            Harga di bawah modal
                          </StatusBadge>
                        ) : null}
                      </div>
                    </td>
                    <td className="px-4 py-3">
                      <StatusBadge kind={product.is_active ? "success" : "neutral"}>
                        {product.is_active ? "Aktif" : "Nonaktif"}
                      </StatusBadge>
                    </td>
                    <td className="px-4 py-2">
                      <div className="flex justify-end gap-1">
                        <Link
                          to={`/produk/${product.id}`}
                          className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-3 text-sm font-semibold text-on-surface hover:bg-surface-container-low"
                        >
                          <Eye aria-hidden="true" size={17} />
                          Detail
                        </Link>
                        {canWrite ? (
                          <>
                            <Button
                              variant="tonal"
                              onClick={() => openEditProduct(product.id)}
                            >
                              Ubah
                            </Button>
                            <Button
                              variant={product.is_active ? "danger" : "outlined"}
                              onClick={() => {
                                if (product.is_active) {
                                  setDeactivateError(null);
                                  setDeactivating(product);
                                } else {
                                  void activateProduct(product);
                                }
                              }}
                            >
                              {product.is_active ? "Nonaktifkan" : "Aktifkan"}
                            </Button>
                          </>
                        ) : null}
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <div className="space-y-3 lg:hidden">
            {products.map((product) => (
              <ProductCard
                key={product.id}
                product={product}
                categoryName={categoryNames.get(product.category_id) ?? "—"}
                unitName={unitNames.get(product.base_unit_id) ?? "—"}
                canWrite={canWrite}
                onEdit={() => openEditProduct(product.id)}
                onSetActive={() => {
                  if (product.is_active) {
                    setDeactivateError(null);
                    setDeactivating(product);
                  } else {
                    void activateProduct(product);
                  }
                }}
              />
            ))}
          </div>

          <div className="flex items-center justify-between gap-3">
            <p className="text-sm text-on-surface-variant">
              Menampilkan {total === 0 ? 0 : pageOffset + 1}–
              {pageOffset + products.length} dari {total} produk
            </p>
            <div className="flex gap-2">
              <Button
                variant="outlined"
                disabled={!hasPrevious || loading}
                onClick={previousPage}
              >
                Sebelumnya
              </Button>
              <Button
                variant="outlined"
                disabled={!canGoNext || !products.length || loading}
                onClick={nextPage}
              >
                Selanjutnya
              </Button>
            </div>
          </div>
        </>
      )}

      <ProductFormDialog
        open={formOpen}
        productId={editingProductId}
        categories={categories}
        units={units}
        canWrite={canWrite}
        onClose={() => setFormOpen(false)}
        onSaved={saveProduct}
        onManageCategories={() => openManager("categories", true)}
        onManageUnits={() => openManager("units", true)}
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
        open={deactivating !== null}
        onClose={() => {
          if (!deactivateLoading) setDeactivating(null);
        }}
        title="Nonaktifkan produk?"
        description="Produk tidak lagi tersedia untuk transaksi baru."
        variant="warning"
      >
        {deactivateError ? (
          <p role="alert" className="mb-4 rounded-sm bg-error-container p-3 text-sm text-on-error-container">
            {deactivateError}
          </p>
        ) : null}
        <p className="mb-5 text-sm text-on-surface-variant">
          {deactivating?.name}
        </p>
        <div className="flex justify-end gap-3">
          <Button
            variant="outlined"
            disabled={deactivateLoading}
            onClick={() => setDeactivating(null)}
          >
            Batal
          </Button>
          <Button
            variant="danger"
            disabled={deactivateLoading}
            onClick={() => void confirmDeactivate()}
          >
            {deactivateLoading ? "Menyimpan..." : "Ya, nonaktifkan"}
          </Button>
        </div>
      </Modal>
    </section>
  );
}
