import { beforeEach, describe, expect, it, vi } from "vitest";

const { rpc } = vi.hoisted(() => ({ rpc: vi.fn() }));

vi.mock("../lib/supabase", () => ({
  supabase: { rpc },
}));

import {
  createProduct,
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
});
