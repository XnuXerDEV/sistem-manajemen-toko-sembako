import { render, screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { ProductsPage } from "./ProductsPage";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  getProductLookups: vi.fn(),
  listProductMaster: vi.fn(),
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
  listProductMaster: mocks.listProductMaster,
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
  reference_cost: "13000",
  price_below_cost: true,
};

const secondProduct = {
  ...firstProduct,
  id: "product-2",
  sku: "SKU-002",
  name: "Gula",
  normal_price: null,
  reference_cost: null,
  price_below_cost: false,
};

function page(items = [firstProduct, secondProduct], total = 2) {
  return { items, total, limit: 50, offset: 0 };
}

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
    categories: [
      { id: "category-1", parent_id: null, name: "Bahan pokok", is_active: true },
    ],
    units: [
      { id: "unit-1", code: "KG", name: "kg", allow_fraction: true, is_active: true },
    ],
  });
  mocks.listProductMaster.mockResolvedValue(page());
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

  it("menampilkan HPP dan lencana hanya untuk produk yang harganya di bawah modal", async () => {
    const { container } = render(productsPage());
    await screen.findAllByText("Beras");

    const table = within(container.querySelector("table") as HTMLElement);
    const berasRow = table.getByRole("row", { name: /Beras/ });
    expect(within(berasRow).getByText("Rp13.000")).toBeInTheDocument();
    expect(
      within(berasRow).getByText("Harga di bawah modal"),
    ).toBeInTheDocument();

    const gulaRow = table.getByRole("row", { name: /Gula/ });
    expect(within(gulaRow).queryByText("Harga di bawah modal")).not.toBeInTheDocument();
    expect(within(gulaRow).getByText("—")).toBeInTheDocument();
    expect(within(gulaRow).getByText("-")).toBeInTheDocument();

    // Tabel dan kartu ponsel sama-sama menampilkan HPP serta lencana.
    expect(screen.getAllByText("Rp13.000")).toHaveLength(2);
    expect(screen.getAllByText("Harga di bawah modal")).toHaveLength(2);
  });

  it("mendebounce pencarian server-side dan memakai offset untuk halaman berikutnya", async () => {
    const user = userEvent.setup();
    mocks.listProductMaster
      .mockResolvedValueOnce(page([firstProduct, secondProduct], 3))
      .mockResolvedValueOnce(page([firstProduct, secondProduct], 3));

    render(productsPage());
    await screen.findAllByText("Beras");
    const search = screen.getByRole("searchbox", {
      name: "Cari produk berdasarkan nama, alias, atau SKU",
    });
    await user.type(search, "beras");
    await new Promise((resolve) => window.setTimeout(resolve, 350));

    await waitFor(() => {
      expect(mocks.listProductMaster).toHaveBeenLastCalledWith({
        search: "beras",
        categoryId: null,
        status: "ALL",
        offset: 0,
      });
    });

    await user.click(screen.getByRole("button", { name: "Selanjutnya" }));
    await waitFor(() => {
      expect(mocks.listProductMaster).toHaveBeenLastCalledWith({
        search: "beras",
        categoryId: null,
        status: "ALL",
        offset: 50,
      });
    });
  });

  it("meneruskan filter status dan kategori ke server", async () => {
    mocks.listProductMaster.mockResolvedValue(page([], 0));
    render(productsPage());
    await screen.findByText("Belum ada produk");

    const user = userEvent.setup();
    await user.selectOptions(screen.getByLabelText("Status produk"), "inactive");

    await waitFor(() => {
      expect(mocks.listProductMaster).toHaveBeenLastCalledWith({
        search: "",
        categoryId: null,
        status: "INACTIVE",
        offset: 0,
      });
    });
  });
});
