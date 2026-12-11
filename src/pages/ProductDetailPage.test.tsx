import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { ProductDetailPage } from "./ProductDetailPage";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  getProduct: vi.fn(),
  getProductLookups: vi.fn(),
  getProductConversions: vi.fn(),
  setProductConversion: vi.fn(),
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
  getProduct: mocks.getProduct,
  getProductLookups: mocks.getProductLookups,
  getProductConversions: mocks.getProductConversions,
  setProductConversion: mocks.setProductConversion,
  removeProductConversion: vi.fn(),
  upsertCategory: vi.fn(),
  upsertUnit: vi.fn(),
  getProductAliases: vi.fn(),
  addProductAlias: vi.fn(),
  removeProductAlias: vi.fn(),
  createProduct: vi.fn(),
  updateProduct: vi.fn(),
}));

vi.mock("./ProductPricingPanels", () => ({
  ProductPricesPanel: () => <div>Panel Harga aktif</div>,
  ProductCostPanel: () => <div>Panel HPP aktif</div>,
  ProductPriceHistoryPanel: () => <div>Panel Riwayat aktif</div>,
}));
vi.mock("./CustomerSpecialPricePanels", () => ({
  ProductCustomerPricesPanel: () => <div>Panel Harga Khusus pelanggan</div>,
}));

beforeEach(() => {
  vi.clearAllMocks();
  mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
  mocks.getProduct.mockResolvedValue({
    id: "product-1",
    sku: "SKU-001",
    name: "Beras",
    category_id: "category-1",
    base_unit_id: "unit-1",
    purchase_unit_id: "unit-2",
    sale_unit_id: "unit-2",
    min_stock: "0",
    is_active: true,
  });
  mocks.getProductLookups.mockResolvedValue({
    categories: [
      { id: "category-1", parent_id: null, name: "Bahan pokok", is_active: true },
    ],
    units: [
      { id: "unit-1", code: "KG", name: "kg", allow_fraction: true, is_active: true },
      { id: "unit-2", code: "KAR", name: "karung", allow_fraction: false, is_active: true },
    ],
  });
  mocks.getProductConversions.mockResolvedValue([]);
  mocks.setProductConversion.mockResolvedValue({});
});

function renderDetail() {
  return render(
    <MemoryRouter initialEntries={["/produk/product-1"]}>
      <Routes>
        <Route path="/produk/:productId" element={<ProductDetailPage />} />
      </Routes>
    </MemoryRouter>,
  );
}

describe("ProductDetailPage", () => {
  it("mengaktifkan tab Harga, HPP, Riwayat, dan Harga Khusus", async () => {
    const user = userEvent.setup();
    renderDetail();

    await user.click(await screen.findByRole("tab", { name: "Harga" }));
    expect(await screen.findByText("Panel Harga aktif")).toBeInTheDocument();

    await user.click(screen.getByRole("tab", { name: "HPP Referensi" }));
    expect(await screen.findByText("Panel HPP aktif")).toBeInTheDocument();

    await user.click(screen.getByRole("tab", { name: "Riwayat" }));
    expect(await screen.findByText("Panel Riwayat aktif")).toBeInTheDocument();
    await user.click(screen.getByRole("tab", { name: "Harga Khusus" }));
    expect(await screen.findByText("Panel Harga Khusus pelanggan")).toBeInTheDocument();
    expect(screen.getByRole("tab", { name: "Harga Khusus" })).toBeEnabled();
  });

  it("mewajibkan alasan sebelum menyimpan konversi", async () => {
    const user = userEvent.setup();
    renderDetail();

    await user.click(await screen.findByRole("button", { name: "Tambah Satuan" }));
    expect(
      await screen.findByText(
        "Isi berapa kg dalam 1 karung. Contoh: bila 1 karung = 0,001 kg, isi 0,001.",
      ),
    ).toBeInTheDocument();
    await user.type(screen.getByLabelText("Faktor ke kg"), "2");
    const reason = screen.getByLabelText("Alasan perubahan (wajib)");
    expect(reason).toBeRequired();
    fireEvent.click(screen.getByRole("button", { name: "Simpan Konversi" }));
    expect(mocks.setProductConversion).not.toHaveBeenCalled();

    await user.type(reason, "Kemasan baru");
    await user.click(screen.getByRole("button", { name: "Simpan Konversi" }));

    await waitFor(() => {
      expect(mocks.setProductConversion).toHaveBeenCalledWith({
        productId: "product-1",
        unitId: "unit-2",
        factorToBase: "2",
        reason: "Kemasan baru",
      });
    });
    expect(await screen.findByText("Konversi satuan tersimpan.")).toBeInTheDocument();
  });
});
