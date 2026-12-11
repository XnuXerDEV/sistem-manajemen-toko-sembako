import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  ProductCostPanel,
  ProductPriceHistoryPanel,
  ProductPricesPanel,
} from "./ProductPricingPanels";
import type { Product, ProductConversion, Unit } from "../services/productService";
import type { PriceHistory } from "../services/pricingService";

const mocks = vi.hoisted(() => ({
  deactivateProductPrice: vi.fn(),
  getPricingSettings: vi.fn(),
  getProductCost: vi.fn(),
  getProfileNames: vi.fn(),
  listPriceHistory: vi.fn(),
  listProductPrices: vi.fn(),
  setMinimumMargin: vi.fn(),
  setProductCost: vi.fn(),
  setProductPrice: vi.fn(),
}));

vi.mock("../services/pricingService", () => ({
  PricingServiceError: class PricingServiceError extends Error {
    code?: string;
    constructor(message: string, code?: string) {
      super(message);
      this.code = code;
    }
  },
  deactivateProductPrice: mocks.deactivateProductPrice,
  getPricingSettings: mocks.getPricingSettings,
  getProductCost: mocks.getProductCost,
  getProfileNames: mocks.getProfileNames,
  listPriceHistory: mocks.listPriceHistory,
  listProductPrices: mocks.listProductPrices,
  setMinimumMargin: mocks.setMinimumMargin,
  setProductCost: mocks.setProductCost,
  setProductPrice: mocks.setProductPrice,
}));

const product: Product = {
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

const units: Unit[] = [
  {
    id: "unit-1",
    code: "KG",
    name: "Kilogram",
    allow_fraction: true,
    is_active: true,
  },
  {
    id: "unit-2",
    code: "KAR",
    name: "Karung",
    allow_fraction: false,
    is_active: true,
  },
];

const conversions: ProductConversion[] = [
  {
    id: "conversion-1",
    product_id: "product-1",
    unit_id: "unit-2",
    factor_to_base: "50",
  },
];

const price = {
  id: "price-1",
  product_id: "product-1",
  price_type: "NORMAL" as const,
  unit_id: "unit-1",
  min_quantity: null,
  price: "999",
  is_active: true,
  updated_at: "2026-12-11T00:00:00Z",
  updated_by: "user-1",
};

beforeEach(() => {
  vi.clearAllMocks();
  mocks.listProductPrices.mockResolvedValue([]);
  mocks.getProductCost.mockResolvedValue({
    product_id: product.id,
    reference_cost: "1000",
    updated_at: "2026-12-10T00:00:00Z",
    updated_by: "user-1",
    sku: product.sku,
    name: product.name,
  });
  mocks.getPricingSettings.mockResolvedValue({
    min_margin_percent: null,
    updated_at: "2026-12-10T00:00:00Z",
    updated_by: "user-1",
  });
  mocks.getProfileNames.mockResolvedValue(new Map([["user-1", "Admin Toko"]]));
  mocks.setProductPrice.mockResolvedValue([]);
  mocks.deactivateProductPrice.mockResolvedValue(undefined);
  mocks.setProductCost.mockResolvedValue([]);
  mocks.setMinimumMargin.mockResolvedValue({
    min_margin_percent: null,
    updated_at: "2026-12-11T00:00:00Z",
    updated_by: "user-1",
  });
  mocks.listPriceHistory.mockResolvedValue({ items: [], hasMore: false });
});

describe("ProductPricesPanel", () => {
  it("membatasi tombol tulis ke ADMIN dan menonaktifkan tambah jika HPP belum ada", async () => {
    mocks.listProductPrices.mockResolvedValue([price]);
    mocks.getProductCost.mockResolvedValue({
      product_id: product.id,
      reference_cost: null,
      updated_at: null,
      updated_by: null,
      sku: product.sku,
      name: product.name,
    });
    const { rerender } = render(
      <ProductPricesPanel
        product={product}
        units={units}
        conversions={conversions}
        canWrite
        onGoCost={vi.fn()}
      />,
    );

    expect(await screen.findByText(/Tetapkan HPP referensi dulu/)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Tambah Harga" })).toBeDisabled();
    expect(screen.queryByText("Harga di bawah modal")).not.toBeInTheDocument();

    rerender(
      <ProductPricesPanel
        product={product}
        units={units}
        conversions={conversions}
        canWrite={false}
        onGoCost={vi.fn()}
      />,
    );
    await waitFor(() => {
      expect(screen.queryByRole("button", { name: "Tambah Harga" })).not.toBeInTheDocument();
    });
  });

  it("menandai harga aktif di bawah HPP dengan faktor satuan", async () => {
    mocks.listProductPrices.mockResolvedValue([price]);
    render(
      <ProductPricesPanel
        product={product}
        units={units}
        conversions={conversions}
        canWrite={false}
        onGoCost={vi.fn()}
      />,
    );

    expect(await screen.findAllByText("Harga di bawah modal")).not.toHaveLength(0);
  });

  it("menyembunyikan harga nonaktif sampai sakelar diaktifkan", async () => {
    const user = userEvent.setup();
    mocks.listProductPrices.mockResolvedValue([
      { ...price, is_active: false },
    ]);
    render(
      <ProductPricesPanel
        product={product}
        units={units}
        conversions={conversions}
        canWrite={false}
        onGoCost={vi.fn()}
      />,
    );

    expect(await screen.findByText(/Belum ada harga aktif/)).toBeInTheDocument();
    expect(screen.queryByText("Rp999")).not.toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Tampilkan nonaktif" }));
    expect(await screen.findAllByText("Rp999")).not.toHaveLength(0);
  });

  it("mensyaratkan alasan dan menampilkan warning margin dari server", async () => {
    const user = userEvent.setup();
    mocks.setProductPrice.mockResolvedValue([
      {
        code: "MARGIN_LOW",
        message: "Margin harga berada di bawah batas minimum yang ditetapkan.",
        margin_percent: "8.5",
        min_margin_percent: "10",
      },
    ]);
    render(
      <ProductPricesPanel
        product={product}
        units={units}
        conversions={conversions}
        canWrite
        onGoCost={vi.fn()}
      />,
    );

    await user.click((await screen.findAllByRole("button", { name: "Tambah Harga" }))[0]);
    await user.type(screen.getByLabelText("Harga (Rp)"), "1200");
    const reason = screen.getByLabelText("Alasan perubahan (wajib)");
    expect(reason).toBeRequired();
    fireEvent.click(screen.getByRole("button", { name: "Simpan Harga" }));
    expect(mocks.setProductPrice).not.toHaveBeenCalled();

    await user.type(reason, "Penyesuaian harga");
    await user.click(screen.getByRole("button", { name: "Simpan Harga" }));
    expect(
      await screen.findByText("Margin 8,5%; batas minimum 10%."),
    ).toBeInTheDocument();
    expect(mocks.setProductPrice).toHaveBeenCalledWith({
      productId: "product-1",
      priceType: "NORMAL",
      unitId: "unit-1",
      minQuantity: null,
      price: "1200",
      reason: "Penyesuaian harga",
    });
  });

  it("mensyaratkan alasan untuk menonaktifkan harga", async () => {
    const user = userEvent.setup();
    mocks.listProductPrices.mockResolvedValue([price]);
    render(
      <ProductPricesPanel
        product={product}
        units={units}
        conversions={conversions}
        canWrite
        onGoCost={vi.fn()}
      />,
    );

    await user.click((await screen.findAllByRole("button", { name: "Nonaktifkan" }))[0]);
    const reason = screen.getByLabelText("Alasan penonaktifan (wajib)");
    expect(reason).toBeRequired();
    fireEvent.click(screen.getByRole("button", { name: "Ya, nonaktifkan" }));
    expect(mocks.deactivateProductPrice).not.toHaveBeenCalled();
  });

  it("mengunci kombinasi aktif saat ubah harga", async () => {
    const user = userEvent.setup();
    mocks.listProductPrices.mockResolvedValue([
      {
        ...price,
        price_type: "WHOLESALE",
        unit_id: "unit-2",
        min_quantity: "5",
        price: "50000",
      },
    ]);
    render(
      <ProductPricesPanel
        product={product}
        units={units}
        conversions={conversions}
        canWrite
        onGoCost={vi.fn()}
      />,
    );

    await user.click((await screen.findAllByRole("button", { name: "Ubah" }))[0]);
    expect(await screen.findByText(/nonaktifkan harga lama lalu tambahkan harga baru/i)).toBeInTheDocument();
    expect(screen.getByLabelText("Jenis harga")).toBeDisabled();
    expect(screen.getByLabelText("Satuan")).toBeDisabled();
    expect(screen.getByLabelText("Jumlah minimum (KAR)")).toBeDisabled();
  });
});

describe("ProductCostPanel", () => {
  it("menampilkan peringatan harga di bawah modal setelah HPP tersimpan", async () => {
    const user = userEvent.setup();
    const onGoPrices = vi.fn();
    mocks.setProductCost.mockResolvedValue([
      {
        code: "PRICE_BELOW_COST",
        price_id: "price-1",
        price_type: "NORMAL",
        unit_id: "unit-2",
        min_quantity: null,
        price: "1200",
        floor_price: "1200.012",
      },
      {
        code: "PRICE_BELOW_COST",
        price_id: "customer-rule-1",
        price_type: null,
        unit_id: "unit-1",
        price: "900",
        floor_price: "1200",
        price_source: "CUSTOMER",
        customer_id: "customer-1",
      },
    ]);
    mocks.getProductCost
      .mockResolvedValueOnce({
        product_id: product.id,
        reference_cost: "1000",
        updated_at: "2026-12-10T00:00:00Z",
        updated_by: "user-1",
        sku: product.sku,
        name: product.name,
      })
      .mockResolvedValue({
        product_id: product.id,
        reference_cost: "1200",
        updated_at: "2026-12-11T00:00:00Z",
        updated_by: "user-1",
        sku: product.sku,
        name: product.name,
      });
    render(
      <MemoryRouter>
        <ProductCostPanel
          product={product}
          units={units}
          conversions={[
            {
              id: "conversion-1",
              product_id: product.id,
              unit_id: "unit-2",
              factor_to_base: "1.00001",
            },
          ]}
          canWrite
          onGoPrices={onGoPrices}
        />
      </MemoryRouter>,
    );

    await user.click(await screen.findByRole("button", { name: "Ubah HPP" }));
    await user.type(screen.getByLabelText("HPP Referensi Baru (Rp)"), "1200");
    const reason = screen.getByLabelText("Alasan perubahan (wajib)");
    expect(reason).toBeRequired();
    fireEvent.click(screen.getByRole("button", { name: "Simpan HPP" }));
    expect(mocks.setProductCost).not.toHaveBeenCalled();
    await user.type(reason, "Biaya terbaru");
    await user.click(screen.getByRole("button", { name: "Simpan HPP" }));

    expect(await screen.findByText(/Harga di bawah modal setelah HPP diperbarui/)).toBeInTheDocument();
    expect(screen.getByText(/batas bawah Rp1.201/)).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Lihat pelanggan" })).toHaveAttribute(
      "href",
      "/pelanggan/customer-1",
    );
    await user.click(screen.getByRole("button", { name: "Buka tab Harga" }));
    expect(onGoPrices).toHaveBeenCalledOnce();
  });

  it("menampilkan HPP dan margin hanya-baca untuk OWNER", async () => {
    render(
      <ProductCostPanel
        product={product}
        units={units}
        conversions={conversions}
        canWrite={false}
        onGoPrices={vi.fn()}
      />,
    );
    expect(await screen.findByText("Rp1.000")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Ubah HPP" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Ubah Batas" })).not.toBeInTheDocument();
  });

  it("meminta alasan untuk perubahan batas margin global", async () => {
    const user = userEvent.setup();
    render(
      <ProductCostPanel
        product={product}
        units={units}
        conversions={conversions}
        canWrite
        onGoPrices={vi.fn()}
      />,
    );
    await user.click(await screen.findByRole("button", { name: "Ubah Batas" }));
    await user.type(screen.getByLabelText("Batas margin (%)"), "12.5");
    expect(screen.getByLabelText("Alasan perubahan (wajib)")).toBeRequired();
    fireEvent.click(screen.getByRole("button", { name: "Simpan Batas" }));
    expect(mocks.setMinimumMargin).not.toHaveBeenCalled();
  });
});

describe("ProductPriceHistoryPanel", () => {
  it("mengambil riwayat 50 baris berikutnya dengan cursor timestamp dan id", async () => {
    const user = userEvent.setup();
    const firstPage: PriceHistory[] = Array.from({ length: 50 }, (_, index) => ({
      id: `price-history-${String(index).padStart(3, "0")}`,
      product_id: product.id,
      price_type: "NORMAL",
      unit_id: "unit-1",
      min_quantity: null,
      old_price: null,
      new_price: "1200",
      reason: "Harga baru",
      changed_by: "user-1",
      changed_at: "2026-12-11T00:00:00Z",
    }));
    mocks.listPriceHistory
      .mockResolvedValueOnce({ items: firstPage, hasMore: true })
      .mockResolvedValueOnce({
        items: [
          {
            ...firstPage[0],
            id: "price-history-next",
            changed_at: "2026-12-10T00:00:00Z",
          },
        ],
        hasMore: false,
      });
    render(
      <ProductPriceHistoryPanel
        product={product}
        units={units}
        conversions={conversions}
        canWrite={false}
      />,
    );

    await user.click(await screen.findByRole("button", { name: "Muat lebih banyak" }));
    await waitFor(() => {
      expect(mocks.listPriceHistory).toHaveBeenLastCalledWith({
        productId: "product-1",
        cursor: {
          changed_at: "2026-12-11T00:00:00Z",
          id: "price-history-049",
        },
      });
    });
    expect(mocks.listPriceHistory).toHaveBeenCalledTimes(2);
    expect(screen.queryByRole("button", { name: "Muat lebih banyak" })).not.toBeInTheDocument();
    expect(screen.getAllByText(/Baru/).length).toBeGreaterThan(0);
  });
});
