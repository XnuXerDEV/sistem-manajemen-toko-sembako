import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { ProductsPage } from "./ProductsPage";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  getProductLookups: vi.fn(),
  listProducts: vi.fn(),
  setProductActive: vi.fn(),
}));

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/productService", () => ({
  ProductServiceError: class ProductServiceError extends Error {
    code?: string;
    constructor(message: string, code?: string) {
      super(message);
      this.code = code;
    }
  },
  getProductLookups: mocks.getProductLookups,
  listProducts: mocks.listProducts,
  setProductActive: mocks.setProductActive,
  upsertCategory: vi.fn(),
  upsertUnit: vi.fn(),
  getProduct: vi.fn(),
  getProductAliases: vi.fn(),
  addProductAlias: vi.fn(),
  removeProductAlias: vi.fn(),
  createProduct: vi.fn(),
  updateProduct: vi.fn(),
}));

const firstProduct = {
  id: "product-1",
  sku: "SKU-001",
  name: "Beras",
  category_id: "category-1",
  base_unit_id: "unit-1",
  purchase_unit_id: "unit-1",
  sale_unit_id: "unit-1",
  min_stock: "0",
  is_active: true,
  normal_price: "12500",
};

function productsPage() {
  return (
    <MemoryRouter>
      <ProductsPage />
    </MemoryRouter>
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
  mocks.getProductLookups.mockResolvedValue({
    categories: [{ id: "category-1", parent_id: null, name: "Bahan pokok", is_active: true }],
    units: [{ id: "unit-1", code: "KG", name: "kg", allow_fraction: true, is_active: true }],
  });
  mocks.listProducts.mockResolvedValue({ items: [firstProduct], hasMore: false });
});

describe("ProductsPage", () => {
  it("menampilkan aksi tulis untuk ADMIN dan menyembunyikannya untuk OWNER", async () => {
    const { rerender } = render(productsPage());

    expect(
      await screen.findByRole("button", { name: "Tambah Produk" }),
    ).toBeInTheDocument();
    expect(screen.getAllByRole("button", { name: "Ubah" }).length).toBeGreaterThan(0);

    mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
    rerender(productsPage());

    expect(await screen.findByText("Hanya baca")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Tambah Produk" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Kelola Kategori" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Kelola Satuan" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Ubah" })).not.toBeInTheDocument();
  });

  it("mendebounce pencarian dan meneruskan cursor saat pindah halaman", async () => {
    const user = userEvent.setup();
    mocks.listProducts
      .mockResolvedValueOnce({
        items: [
          firstProduct,
          { ...firstProduct, id: "product-2", sku: "SKU-002", name: "Gula" },
        ],
        hasMore: true,
      })
      .mockResolvedValueOnce({
        items: [
          firstProduct,
          { ...firstProduct, id: "product-2", sku: "SKU-002", name: "Gula" },
        ],
        hasMore: true,
      })
      .mockResolvedValueOnce({
        items: [
          { ...firstProduct, id: "product-3", sku: "SKU-003", name: "Minyak" },
        ],
        hasMore: false,
      });

    render(productsPage());
    await screen.findAllByText("Beras");
    const search = screen.getByRole("searchbox", {
      name: "Cari produk berdasarkan nama, alias, atau SKU",
    });
    await user.type(search, "beras");
    await new Promise((resolve) => window.setTimeout(resolve, 350));

    await waitFor(() => {
      expect(mocks.listProducts).toHaveBeenLastCalledWith({
        search: "beras",
        categoryId: null,
        isActive: null,
        cursor: null,
      });
    });

    await user.click(screen.getByRole("button", { name: "Selanjutnya" }));
    await waitFor(() => {
      expect(mocks.listProducts).toHaveBeenLastCalledWith({
        search: "beras",
        categoryId: null,
        isActive: null,
        cursor: "SKU-002",
      });
    });
    expect(await screen.findAllByText("Minyak")).not.toHaveLength(0);
  });
});
