import { beforeEach, describe, expect, it, vi } from "vitest";

const { from, rpc } = vi.hoisted(() => ({
  from: vi.fn(),
  rpc: vi.fn(),
}));

vi.mock("../lib/supabase", () => ({
  supabase: { from, rpc },
}));

import {
  PricingServiceError,
  listPriceHistory,
  listProductPrices,
  setMinimumMargin,
  setProductCost,
  setProductPrice,
} from "./pricingService";

const priceInput = {
  productId: "product-1",
  priceType: "NORMAL" as const,
  unitId: "unit-1",
  minQuantity: null,
  price: "12500",
  reason: "Penyesuaian harga",
};

beforeEach(() => {
  vi.clearAllMocks();
});

function historyQuery(result: { data: unknown; error: null }) {
  const builder = {
    select: vi.fn(() => builder),
    eq: vi.fn(() => builder),
    or: vi.fn(() => builder),
    order: vi.fn(() => builder),
    limit: vi.fn(() => builder),
    then: (resolve: (value: typeof result) => unknown) =>
      Promise.resolve(result).then(resolve),
  };
  from.mockReturnValue(builder);
  return builder;
}

function priceQuery(result: { data: unknown; error: null }) {
  const builder = {
    select: vi.fn(() => builder),
    eq: vi.fn(() => builder),
    order: vi.fn(() => builder),
    then: (resolve: (value: typeof result) => unknown) =>
      Promise.resolve(result).then(resolve),
  };
  from.mockReturnValue(builder);
  return builder;
}

describe("pricingService", () => {
  it("meneruskan warning MARGIN_LOW dari master_price_set", async () => {
    rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          id: "price-1",
          warnings: [
            {
              code: "MARGIN_LOW",
              message: "Margin di bawah batas.",
              margin_percent: 8.5,
              min_margin_percent: 10,
            },
          ],
        },
      },
      error: null,
    });

    await expect(setProductPrice(priceInput)).resolves.toEqual([
      {
        code: "MARGIN_LOW",
        message: "Margin di bawah batas.",
        margin_percent: "8.5",
        min_margin_percent: "10",
      },
    ]);
    expect(rpc).toHaveBeenCalledWith("master_price_set", {
      p_product_id: "product-1",
      p_price_type: "NORMAL",
      p_unit_id: "unit-1",
      p_min_quantity: null,
      p_price: "12500",
      p_reason: "Penyesuaian harga",
    });
  });

  it("meneruskan daftar warning PRICE_BELOW_COST saat HPP tersimpan", async () => {
    rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          product_id: "product-1",
          reference_cost: 10000,
          warnings: [
            {
              code: "PRICE_BELOW_COST",
              price_id: "price-1",
              price_type: "NORMAL",
              unit_id: "unit-1",
              min_quantity: null,
              price: 12000,
              floor_price: 15000,
            },
          ],
        },
      },
      error: null,
    });

    await expect(
      setProductCost({
        productId: "product-1",
        referenceCost: "10000",
        reason: "HPP diperbarui",
      }),
    ).resolves.toEqual([
      {
        code: "PRICE_BELOW_COST",
        price_id: "price-1",
        price_type: "NORMAL",
        unit_id: "unit-1",
        min_quantity: null,
        price: "12000",
        floor_price: "15000",
      },
    ]);
  });

  it.each(["MD01", "MD02", "MD03", "AUTH2"])(
    "menampilkan pesan server untuk kode %s",
    async (code) => {
      rpc.mockResolvedValue({
        data: {
          ok: false,
          error: { code, message: `Pesan server ${code}.` },
        },
        error: null,
      });

      await expect(setProductPrice(priceInput)).rejects.toMatchObject({
        name: "PricingServiceError",
        code,
        message: `Pesan server ${code}.`,
      });
    },
  );

  it("menolak aksi tulis tanpa alasan sebelum memanggil RPC", async () => {
    await expect(
      setProductPrice({ ...priceInput, reason: "   " }),
    ).rejects.toMatchObject({
      name: "PricingServiceError",
      message: "Alasan wajib diisi.",
    } satisfies Partial<PricingServiceError>);
    await expect(
      setProductCost({
        productId: "product-1",
        referenceCost: "0",
        reason: "",
      }),
    ).rejects.toThrow("Alasan wajib diisi.");
    await expect(
      setMinimumMargin({
        minMarginPercent: "10",
        reason: " ",
      }),
    ).rejects.toThrow("Alasan wajib diisi.");
    expect(rpc).not.toHaveBeenCalled();
  });

  it("menyimpan batas margin kosong sebagai NULL dengan alasan", async () => {
    rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          min_margin_percent: null,
          updated_at: "2026-12-11T00:00:00Z",
          updated_by: "user-1",
        },
      },
      error: null,
    });

    await expect(
      setMinimumMargin({
        minMarginPercent: null,
        reason: "Matikan batas margin",
      }),
    ).resolves.toMatchObject({ min_margin_percent: null });
    expect(rpc).toHaveBeenCalledWith("master_pricing_margin_set", {
      p_min_margin_percent: null,
      p_reason: "Matikan batas margin",
    });
  });

  it("menerapkan cursor timestamp/id dan batas 50+1 pada riwayat", async () => {
    const pageRows = Array.from({ length: 51 }, (_, index) => ({
      id: `history-${index}`,
      product_id: "product-1",
      price_type: "NORMAL",
      unit_id: "unit-1",
      min_quantity: null,
      old_price: null,
      new_price: "1200",
      reason: "Harga baru",
      changed_by: "user-1",
      changed_at: "2026-12-11T00:00:00Z",
    }));
    const builder = historyQuery({ data: pageRows, error: null });

    const page = await listPriceHistory({
      productId: "product-1",
      cursor: {
        changed_at: "2026-12-11T00:00:00Z",
        id: "history-last",
      },
    });

    expect(page.items).toHaveLength(50);
    expect(page.hasMore).toBe(true);
    expect(builder.or).toHaveBeenCalledWith(
      "changed_at.lt.2026-12-11T00:00:00Z,and(changed_at.eq.2026-12-11T00:00:00Z,id.lt.history-last)",
    );
    expect(builder.order.mock.calls).toEqual([
      ["changed_at", { ascending: false }],
      ["id", { ascending: false }],
    ]);
    expect(builder.limit).toHaveBeenCalledWith(51);
  });

  it("membaca harga aktif dan nonaktif dengan nilai Rupiah sebagai teks", async () => {
    const builder = priceQuery({
      data: [
        {
          id: "price-1",
          product_id: "product-1",
          price_type: "NORMAL",
          unit_id: "unit-1",
          min_quantity: null,
          price: "9007199254740993",
          is_active: false,
          updated_at: "2026-12-11T00:00:00Z",
          updated_by: "user-1",
        },
      ],
      error: null,
    });

    await expect(listProductPrices("product-1")).resolves.toEqual([
      {
        id: "price-1",
        product_id: "product-1",
        price_type: "NORMAL",
        unit_id: "unit-1",
        min_quantity: null,
        price: "9007199254740993",
        is_active: false,
        updated_at: "2026-12-11T00:00:00Z",
        updated_by: "user-1",
      },
    ]);
    expect(builder.select).toHaveBeenCalledWith(
      expect.stringContaining("price:price::text"),
    );
    expect(builder.eq).toHaveBeenCalledWith("product_id", "product-1");
  });
});
