import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  deactivateCustomerPrice,
  listCustomerPriceHistory,
  listCustomerPrices,
  listProductCustomerPrices,
  setCustomerPrice,
} from "./customerPriceService";

const mocks = vi.hoisted(() => ({
  rpc: vi.fn(),
  from: vi.fn(),
  queryResult: { data: null as unknown, error: null as unknown },
}));

vi.mock("../lib/supabase", () => ({
  supabase: {
    rpc: mocks.rpc,
    from: mocks.from,
  },
}));

const rule = {
  rule_id: "rule-1",
  customer_id: "customer-1",
  product_id: "product-1",
  product_name: "Beras",
  sku: "SKU-001",
  unit_id: "unit-1",
  unit_code: "KG",
  price: 15000,
  is_active: true,
  updated_at: "2026-12-11T00:00:00Z",
};

const history = {
  id: "history-1",
  customer_id: "customer-1",
  product_id: "product-1",
  unit_id: "unit-1",
  old_price: null,
  new_price: "15000",
  reason: "Kontrak grosir",
  changed_by: "user-1",
  changed_at: "2026-12-11T00:00:00Z",
  product: { name: "Beras", sku: "SKU-001" },
  unit: { code: "KG" },
};

function makeQuery() {
  const query = {
    select: vi.fn(() => query),
    eq: vi.fn(() => query),
    or: vi.fn(() => query),
    order: vi.fn(() => query),
    limit: vi.fn(() => Promise.resolve(mocks.queryResult)),
    then: (resolve: (value: unknown) => unknown, reject: (reason: unknown) => unknown) =>
      Promise.resolve(mocks.queryResult).then(resolve, reject),
  };
  mocks.from.mockReturnValue(query);
  return query;
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.queryResult = { data: [], error: null };
  mocks.rpc.mockResolvedValue({
    data: { ok: true, data: { items: [rule] } },
    error: null,
  });
});

describe("customerPriceService", () => {
  it("membaca daftar melalui RPC dan meneruskan filter nonaktif", async () => {
    await expect(listCustomerPrices("customer-1", true)).resolves.toEqual([
      { ...rule, price: "15000" },
    ]);
    expect(mocks.rpc).toHaveBeenCalledWith("master_customer_price_list", {
      p_customer_id: "customer-1",
      p_include_inactive: true,
    });
  });

  it("membaca riwayat dengan cursor dan mengambil satu baris ekstra untuk hasMore", async () => {
    const query = makeQuery();
    mocks.queryResult = {
      data: Array.from({ length: 51 }, (_, index) => ({
        ...history,
        id: `history-${index}`,
      })),
      error: null,
    };
    const page = await listCustomerPriceHistory({
      customerId: "customer-1",
      cursor: { changed_at: history.changed_at, id: "history-50" },
    });

    expect(page.items).toHaveLength(50);
    expect(page.hasMore).toBe(true);
    expect(page.items[0]).toMatchObject({
      product_name: "Beras",
      sku: "SKU-001",
      unit_code: "KG",
      old_price: null,
    });
    expect(mocks.from).toHaveBeenCalledWith("customer_price_histories");
    expect(query.or).toHaveBeenCalledWith(
      `changed_at.lt.${history.changed_at},and(changed_at.eq.${history.changed_at},id.lt.history-50)`,
    );
    expect(query.limit).toHaveBeenCalledWith(51);
    expect(query.order).toHaveBeenNthCalledWith(1, "changed_at", {
      ascending: false,
    });
    expect(query.order).toHaveBeenNthCalledWith(2, "id", {
      ascending: false,
    });
  });

  it("memetakan aturan harga produk beserta relasi pelanggan dan satuan", async () => {
    const query = makeQuery();
    mocks.queryResult = {
      data: [
        {
          id: "rule-1",
          customer_id: "customer-1",
          product_id: "product-1",
          unit_id: "unit-1",
          price: "15000",
          is_active: true,
          updated_at: "2026-12-11T00:00:00Z",
          customer: { name: "Warung Sari", category: "GROSIR" },
          unit: { code: "KG" },
        },
      ],
      error: null,
    };

    await expect(listProductCustomerPrices("product-1", true)).resolves.toEqual([
      {
        rule_id: "rule-1",
        customer_id: "customer-1",
        customer_name: "Warung Sari",
        customer_category: "GROSIR",
        product_id: "product-1",
        unit_id: "unit-1",
        unit_code: "KG",
        price: "15000",
        is_active: true,
        updated_at: "2026-12-11T00:00:00Z",
      },
    ]);
    expect(mocks.from).toHaveBeenCalledWith("customer_price_rules");
    expect(query.eq).toHaveBeenCalledWith("product_id", "product-1");
    expect(query.eq).not.toHaveBeenCalledWith("is_active", true);

    const activeQuery = makeQuery();
    await listProductCustomerPrices("product-1");
    expect(activeQuery.eq).toHaveBeenCalledWith("is_active", true);
  });

  it("mengirim harga dan alasan; warning MARGIN_LOW tetap terbawa", async () => {
    const warning = {
      code: "MARGIN_LOW",
      message: "Margin di bawah batas.",
      margin_percent: "5",
      min_margin_percent: "10",
    };
    mocks.rpc.mockResolvedValue({
      data: { ok: true, data: { warnings: [warning] } },
      error: null,
    });

    await expect(
      setCustomerPrice({
        customerId: "customer-1",
        productId: "product-1",
        unitId: "unit-1",
        price: "15000",
        reason: "  Kontrak grosir  ",
      }),
    ).resolves.toEqual([warning]);
    expect(mocks.rpc).toHaveBeenCalledWith("master_customer_price_set", {
      p_customer_id: "customer-1",
      p_product_id: "product-1",
      p_unit_id: "unit-1",
      p_price: "15000",
      p_reason: "Kontrak grosir",
    });
  });

  it("mempertahankan kode dan pesan server MD01/MD02/MD03 serta memetakan AUTH2", async () => {
    const errors = [
      ["MD01", "Aturan harga sudah ada."],
      ["MD02", "HPP referensi belum ditetapkan."],
      ["MD03", "Produk tidak ditemukan."],
      ["AUTH2", "Tidak berwenang."],
    ] as const;
    for (const [code, message] of errors) {
      mocks.rpc.mockResolvedValueOnce({
        data: { ok: false, code, message },
        error: null,
      });
      try {
        await listCustomerPrices("customer-1");
        throw new Error("Expected the RPC error to be surfaced.");
      } catch (error) {
        expect(error).toMatchObject({ code });
        expect((error as Error).message).toBe(
          code === "AUTH2"
            ? "Anda tidak memiliki izin untuk tindakan ini."
            : message,
        );
      }
    }
  });

  it("mewajibkan alasan saat simpan/nonaktif dan mengirim RPC penonaktifan", async () => {
    await expect(
      setCustomerPrice({
        customerId: "customer-1",
        productId: "product-1",
        unitId: "unit-1",
        price: "15000",
        reason: " ",
      }),
    ).rejects.toMatchObject({ code: "MD02" });
    await expect(deactivateCustomerPrice("rule-1", " ")).rejects.toMatchObject({
      code: "MD02",
    });
    expect(mocks.rpc).not.toHaveBeenCalled();

    mocks.rpc.mockResolvedValue({
      data: { ok: true, data: { id: "rule-1" } },
      error: null,
    });
    await deactivateCustomerPrice("rule-1", "Kontrak selesai");
    expect(mocks.rpc).toHaveBeenCalledWith(
      "master_customer_price_deactivate",
      { p_rule_id: "rule-1", p_reason: "Kontrak selesai" },
    );
  });
});
