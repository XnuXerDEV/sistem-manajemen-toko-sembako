import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  CustomerSpecialPricingPanel,
  ProductCustomerPricesPanel,
} from "./CustomerSpecialPricePanels";
import {
  CustomerPriceServiceError,
  type CustomerPriceHistory,
} from "../services/customerPriceService";

const mocks = vi.hoisted(() => ({
  getProduct: vi.fn(),
  getProductConversions: vi.fn(),
  getProductLookups: vi.fn(),
  listProducts: vi.fn(),
  getProductCost: vi.fn(),
  getProfileNames: vi.fn(),
  listCustomerPrices: vi.fn(),
  listCustomerPriceHistory: vi.fn(),
  listProductCustomerPrices: vi.fn(),
  setCustomerPrice: vi.fn(),
  deactivateCustomerPrice: vi.fn(),
}));

vi.mock("../services/customerPriceService", () => ({
  CustomerPriceServiceError: class CustomerPriceServiceError extends Error {
    code?: string;
    constructor(message: string, code?: string) {
      super(message);
      this.code = code;
    }
  },
  deactivateCustomerPrice: mocks.deactivateCustomerPrice,
  listCustomerPriceHistory: mocks.listCustomerPriceHistory,
  listCustomerPrices: mocks.listCustomerPrices,
  listProductCustomerPrices: mocks.listProductCustomerPrices,
  setCustomerPrice: mocks.setCustomerPrice,
}));

vi.mock("../services/productService", () => ({
  getProduct: mocks.getProduct,
  getProductConversions: mocks.getProductConversions,
  getProductLookups: mocks.getProductLookups,
  listProducts: mocks.listProducts,
}));

vi.mock("../services/pricingService", () => ({
  getProductCost: mocks.getProductCost,
  getProfileNames: mocks.getProfileNames,
}));

const product = {
  id: "product-1",
  sku: "SKU-001",
  name: "Beras",
  category_id: "category-1",
  base_unit_id: "unit-1",
  purchase_unit_id: "unit-1",
  sale_unit_id: "unit-1",
  min_stock: "0",
  is_active: true,
};
const unit = {
  id: "unit-1",
  code: "KG",
  name: "Kilogram",
  allow_fraction: true,
  is_active: true,
};
const rule = {
  rule_id: "rule-1",
  customer_id: "customer-1",
  product_id: "product-1",
  product_name: "Beras",
  sku: "SKU-001",
  unit_id: "unit-1",
  unit_code: "KG",
  price: "999",
  is_active: true,
  updated_at: "2026-12-11T00:00:00Z",
};
const history: CustomerPriceHistory = {
  id: "history-1",
  customer_id: "customer-1",
  product_id: "product-1",
  product_name: "Beras",
  sku: "SKU-001",
  unit_id: "unit-1",
  unit_code: "KG",
  old_price: null,
  new_price: "999",
  reason: "Kontrak grosir",
  changed_by: "user-1",
  changed_at: "2026-12-11T00:00:00Z",
};

function renderCustomerPanel(input?: {
  customerActive?: boolean;
  canWrite?: boolean;
  activeTab?: "prices" | "history";
}) {
  return render(
    <MemoryRouter>
      <CustomerSpecialPricingPanel
        customerId="customer-1"
        customerActive={input?.customerActive ?? true}
        canWrite={input?.canWrite ?? true}
        activeTab={input?.activeTab ?? "prices"}
      />
    </MemoryRouter>,
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.getProduct.mockResolvedValue(product);
  mocks.getProductConversions.mockResolvedValue([]);
  mocks.getProductLookups.mockResolvedValue({
    categories: [],
    units: [unit],
  });
  mocks.listProducts.mockResolvedValue({ items: [product], hasMore: false });
  mocks.getProductCost.mockResolvedValue({
    product_id: product.id,
    reference_cost: "1000",
    updated_at: "2026-12-10T00:00:00Z",
    updated_by: "user-1",
    sku: product.sku,
    name: product.name,
  });
  mocks.getProfileNames.mockResolvedValue(new Map([["user-1", "Admin Toko"]]));
  mocks.listCustomerPrices.mockResolvedValue([rule]);
  mocks.listCustomerPriceHistory.mockResolvedValue({ items: [], hasMore: false });
  mocks.listProductCustomerPrices.mockResolvedValue([]);
  mocks.setCustomerPrice.mockResolvedValue([]);
  mocks.deactivateCustomerPrice.mockResolvedValue(undefined);
});

describe("CustomerSpecialPricingPanel", () => {
  it("membatasi tulis untuk OWNER dan menampilkan nonaktif sebagai hanya-baca", async () => {
    const owner = renderCustomerPanel({ canWrite: false });
    expect(await screen.findAllByText("Beras")).not.toHaveLength(0);
    expect(screen.queryByRole("button", { name: "Tambah Harga Khusus" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Ubah" })).not.toBeInTheDocument();
    owner.unmount();

    renderCustomerPanel({ customerActive: false });
    expect(await screen.findByText(/Pelanggan nonaktif; harga khusus hanya dapat dilihat/)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Tambah Harga Khusus" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Nonaktifkan" })).not.toBeInTheDocument();
  });

  it("menandai harga aktif di bawah modal dengan pembandingan eksak", async () => {
    renderCustomerPanel({ canWrite: false });
    expect(await screen.findAllByText("Harga di bawah modal")).not.toHaveLength(0);
    expect(screen.getAllByText("Rp1.000").length).toBeGreaterThan(0);
  });

  it("membatasi pemuatan HPP empat produk sekaligus dan mempertahankan daftar saat satu gagal", async () => {
    let active = 0;
    let maximum = 0;
    const rows = Array.from({ length: 5 }, (_, index) => ({
      ...rule,
      rule_id: `rule-${index}`,
      product_id: `product-${index}`,
      product_name: `Beras ${index}`,
      sku: `SKU-${index}`,
    }));
    mocks.listCustomerPrices.mockResolvedValue(rows);
    mocks.getProduct.mockImplementation(async (id: string) => ({
      ...product,
      id,
      name: `Beras ${id}`,
    }));
    mocks.getProductCost.mockImplementation(async (id: string) => {
      active += 1;
      maximum = Math.max(maximum, active);
      await new Promise((resolve) => window.setTimeout(resolve, 5));
      active -= 1;
      if (id === "product-4") throw new Error("HPP tidak tersedia.");
      return {
        product_id: id,
        reference_cost: "1000",
        updated_at: "2026-12-10T00:00:00Z",
        updated_by: "user-1",
        sku: "SKU",
        name: "Beras",
      };
    });
    renderCustomerPanel({ canWrite: false });

    expect(
      await screen.findByText(/HPP atau konversi gagal dimuat untuk 1 produk/),
    ).toBeInTheDocument();
    expect(screen.getAllByText("Harga di bawah modal")).not.toHaveLength(0);
    expect(maximum).toBeLessThanOrEqual(4);
  });

  it("memblokir tambah bila HPP belum ditetapkan", async () => {
    const user = userEvent.setup();
    mocks.getProductCost.mockResolvedValue({
      product_id: product.id,
      reference_cost: null,
      updated_at: null,
      updated_by: null,
      sku: product.sku,
      name: product.name,
    });
    mocks.listCustomerPrices.mockResolvedValue([]);
    renderCustomerPanel();

    await user.click(await screen.findByRole("button", { name: "Tambah Harga Khusus" }));
    await user.selectOptions(
      await screen.findByLabelText("Produk aktif"),
      "product-1",
    );
    expect(await screen.findByText(/HPP referensi belum ditetapkan/)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Simpan Harga Khusus" })).toBeDisabled();
    expect(mocks.setCustomerPrice).not.toHaveBeenCalled();
  });

  it("mengarahkan kombinasi aktif yang sama ke Ubah, bukan menyimpan ulang diam-diam", async () => {
    const user = userEvent.setup();
    renderCustomerPanel();
    await user.click(await screen.findByRole("button", { name: "Tambah Harga Khusus" }));
    await user.selectOptions(
      await screen.findByLabelText("Produk aktif"),
      "product-1",
    );

    expect(await screen.findByText("Sudah ada harga khusus aktif untuk kombinasi ini.")).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Ubah harga yang sudah ada" }));
    expect(await screen.findByRole("heading", { name: "Ubah Harga Khusus" })).toBeInTheDocument();
    expect(mocks.setCustomerPrice).not.toHaveBeenCalled();
  });

  it("mewajibkan alasan dan menampilkan penolakan server di bawah HPP sebagai galat", async () => {
    const user = userEvent.setup();
    mocks.listCustomerPrices.mockResolvedValue([]);
    mocks.setCustomerPrice.mockRejectedValue(
      new CustomerPriceServiceError(
        "Harga harus positif dan tidak boleh di bawah HPP referensi dikalikan faktor satuan.",
        "MD02",
      ),
    );
    renderCustomerPanel();
    await user.click(await screen.findByRole("button", { name: "Tambah Harga Khusus" }));
    await user.selectOptions(
      await screen.findByLabelText("Produk aktif"),
      "product-1",
    );
    await user.type(await screen.findByLabelText("Harga Tetap (Rp)"), "500");
    const reason = screen.getByLabelText("Alasan perubahan (wajib)");
    expect(reason).toBeRequired();
    fireEvent.click(screen.getByRole("button", { name: "Simpan Harga Khusus" }));
    expect(mocks.setCustomerPrice).not.toHaveBeenCalled();

    await user.type(reason, "Kontrak khusus");
    await user.click(screen.getByRole("button", { name: "Simpan Harga Khusus" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("tidak boleh di bawah HPP");
    expect(screen.queryByText(/Tetap disimpan/)).not.toBeInTheDocument();
  });

  it("menampilkan MARGIN_LOW sebagai peringatan setelah simpan sukses", async () => {
    const user = userEvent.setup();
    mocks.listCustomerPrices.mockResolvedValue([]);
    mocks.setCustomerPrice.mockResolvedValue([
      {
        code: "MARGIN_LOW",
        message: "Margin di bawah batas.",
        margin_percent: "5",
        min_margin_percent: "10",
      },
    ]);
    renderCustomerPanel();
    await user.click(await screen.findByRole("button", { name: "Tambah Harga Khusus" }));
    await user.selectOptions(
      await screen.findByLabelText("Produk aktif"),
      "product-1",
    );
    await user.type(await screen.findByLabelText("Harga Tetap (Rp)"), "1500");
    await user.type(screen.getByLabelText("Alasan perubahan (wajib)"), "Kontrak baru");
    await user.click(screen.getByRole("button", { name: "Simpan Harga Khusus" }));

    expect(await screen.findByText("Margin 5%; batas minimum 10%.")).toBeInTheDocument();
    expect(mocks.listCustomerPrices).toHaveBeenCalledTimes(2);
  });

  it("mewajibkan alasan penonaktifan", async () => {
    const user = userEvent.setup();
    renderCustomerPanel();
    await screen.findAllByText("Beras");
    await user.click(screen.getAllByRole("button", { name: "Nonaktifkan" })[0]);
    expect(screen.getByLabelText("Alasan penonaktifan (wajib)")).toBeRequired();
    fireEvent.click(screen.getByRole("button", { name: "Ya, nonaktifkan" }));
    expect(mocks.deactivateCustomerPrice).not.toHaveBeenCalled();

    await user.type(screen.getByLabelText("Alasan penonaktifan (wajib)"), "Kontrak selesai");
    await user.click(screen.getByRole("button", { name: "Ya, nonaktifkan" }));
    await waitFor(() => {
      expect(mocks.deactivateCustomerPrice).toHaveBeenCalledWith(
        "rule-1",
        "Kontrak selesai",
      );
    });
  });

  it("memuat riwayat per 50 baris dan memakai cursor terbaru", async () => {
    const user = userEvent.setup();
    const firstPage = Array.from({ length: 50 }, (_, index) => ({
      ...history,
      id: `history-${index}`,
      changed_at: `2026-12-${String(11 - Math.floor(index / 24)).padStart(2, "0")}T00:00:00Z`,
    }));
    mocks.listCustomerPriceHistory
      .mockResolvedValueOnce({ items: firstPage, hasMore: true })
      .mockResolvedValueOnce({ items: [], hasMore: false });
    renderCustomerPanel({ activeTab: "history", canWrite: false });

    expect(await screen.findByRole("button", { name: "Muat lebih banyak" })).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Muat lebih banyak" }));
    await waitFor(() => {
      expect(mocks.listCustomerPriceHistory).toHaveBeenLastCalledWith({
        customerId: "customer-1",
        cursor: {
          changed_at: firstPage[49].changed_at,
          id: firstPage[49].id,
        },
      });
    });
    expect(screen.queryByRole("button", { name: "Muat lebih banyak" })).not.toBeInTheDocument();
  });
});

describe("ProductCustomerPricesPanel", () => {
  it("menampilkan harga produk hanya-baca, batas bawah, status, dan tautan pelanggan", async () => {
    const user = userEvent.setup();
    mocks.listProductCustomerPrices.mockResolvedValue([
      {
        rule_id: "rule-1",
        customer_id: "customer-1",
        customer_name: "Warung Sari",
        customer_category: "GROSIR",
        product_id: product.id,
        unit_id: unit.id,
        unit_code: unit.code,
        price: "999",
        is_active: true,
        updated_at: "2026-12-11T00:00:00Z",
      },
    ]);
    render(
      <MemoryRouter>
        <ProductCustomerPricesPanel
          product={product}
          conversions={[]}
        />
      </MemoryRouter>,
    );

    expect(await screen.findAllByRole("link", { name: "Warung Sari" })).not.toHaveLength(0);
    for (const link of screen.getAllByRole("link", { name: "Warung Sari" })) {
      expect(link).toHaveAttribute("href", "/pelanggan/customer-1");
    }
    expect(screen.getAllByText("Harga di bawah modal")).not.toHaveLength(0);
    expect(screen.getAllByText("Rp1.000").length).toBeGreaterThan(0);
    expect(screen.getByText("Ubah harga khusus dari halaman pelanggan.")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Ubah" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Nonaktifkan" })).not.toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Tampilkan nonaktif" }));
    await waitFor(() => {
      expect(mocks.listProductCustomerPrices).toHaveBeenLastCalledWith(
        product.id,
        true,
      );
    });
    expect(mocks.getProductCost).toHaveBeenCalledTimes(1);
  });
});
