import { beforeEach, describe, expect, it, vi } from "vitest";

const { rpc } = vi.hoisted(() => ({ rpc: vi.fn() }));

vi.mock("../lib/supabase", () => ({
  supabase: { rpc },
}));

import {
  createProduct,
  listProductMaster,
  ProductServiceError,
  setProductConversion,
} from "./productService";

const productInput = {
  name: "Beras",
  categoryId: "category-1",
  baseUnitId: "unit-1",
  purchaseUnitId: "unit-1",
  saleUnitId: "unit-1",
  minStock: "0",
};

beforeEach(() => {
  vi.clearAllMocks();
});

describe("productService", () => {
  it.each([
    ["MD01", "Nama produk sudah digunakan."],
    ["MD02", "Data produk tidak valid."],
    ["AUTH2", "Anda tidak memiliki izin untuk tindakan ini."],
  ])("memetakan galat server %s ke pesan Indonesia", async (code, message) => {
    rpc.mockResolvedValue({
      data: { ok: false, error: { code, message: "Pesan dari server." } },
      error: null,
    });

    await expect(createProduct(productInput)).rejects.toMatchObject({
      name: "ProductServiceError",
      code,
      message: code === "AUTH2" ? message : "Pesan dari server.",
    });
  });

  it("menolak konversi tanpa alasan sebelum memanggil RPC", async () => {
    await expect(
      setProductConversion({
        productId: "product-1",
        unitId: "unit-2",
        factorToBase: "12",
        reason: "   ",
      }),
    ).rejects.toMatchObject({
      name: "ProductServiceError",
      message: "Alasan wajib diisi.",
    } satisfies Partial<ProductServiceError>);
    expect(rpc).not.toHaveBeenCalled();
  });

  it("mengirim alasan dan faktor tanpa konversi floating-point", async () => {
    rpc.mockResolvedValue({
      data: { ok: true, data: { id: "conversion-1" } },
      error: null,
    });

    await setProductConversion({
      productId: "product-1",
      unitId: "unit-2",
      factorToBase: "0.125",
      reason: "Kemasan baru",
    });

    expect(rpc).toHaveBeenCalledWith("master_conversion_set", {
      p_product_id: "product-1",
      p_unit_id: "unit-2",
      p_factor_to_base: "0.125",
      p_reason: "Kemasan baru",
    });
  });

  it("memuat HPP terisi dan lencana harga di bawah modal dari RPC daftar", async () => {
    rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          items: [
            {
              id: "product-1",
              sku: "SKU-000001",
              name: "Beras",
              category_id: "category-1",
              base_unit_id: "unit-1",
              purchase_unit_id: "unit-1",
              sale_unit_id: "unit-1",
              min_stock: "0",
              is_active: true,
              normal_price: "12000",
              reference_cost: "13000",
              price_below_cost: true,
            },
          ],
          total: 1,
          limit: 50,
          offset: 0,
        },
      },
      error: null,
    });

    await expect(
      listProductMaster({
        search: " beras ",
        categoryId: "category-1",
        status: "ALL",
      }),
    ).resolves.toEqual({
      items: [
        expect.objectContaining({
          normal_price: "12000",
          reference_cost: "13000",
          price_below_cost: true,
        }),
      ],
      total: 1,
      limit: 50,
      offset: 0,
    });
    expect(rpc).toHaveBeenCalledWith("master_product_list", {
      p_search: "beras",
      p_category_id: "category-1",
      p_status: "ALL",
      p_limit: 50,
      p_offset: 0,
    });
  });

  it("meneruskan HPP kosong sebagai null dan tanpa lencana", async () => {
    rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          items: [
            {
              id: "product-2",
              sku: "SKU-000002",
              name: "Gula",
              category_id: "category-1",
              base_unit_id: "unit-1",
              purchase_unit_id: "unit-1",
              sale_unit_id: "unit-1",
              min_stock: 0,
              is_active: false,
              normal_price: null,
              reference_cost: null,
              price_below_cost: false,
            },
          ],
          total: 51,
          limit: 50,
          offset: 50,
        },
      },
      error: null,
    });

    const page = await listProductMaster({
      search: "",
      categoryId: null,
      status: "INACTIVE",
      limit: 50,
      offset: 50,
    });

    expect(page.items[0]).toMatchObject({
      normal_price: null,
      reference_cost: null,
      price_below_cost: false,
    });
    expect(rpc).toHaveBeenCalledWith("master_product_list", {
      p_search: null,
      p_category_id: null,
      p_status: "INACTIVE",
      p_limit: 50,
      p_offset: 50,
    });
  });

  it("menolak total atau offset yang tidak valid dari server", async () => {
    rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          items: [],
          total: -1,
          limit: 50,
          offset: 0,
        },
      },
      error: null,
    });

    await expect(
      listProductMaster({
        search: "",
        categoryId: null,
        status: "ACTIVE",
      }),
    ).rejects.toMatchObject({
      name: "ProductServiceError",
      message: "Format jumlah produk dari server tidak valid.",
    });
  });
});
