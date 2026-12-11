import { describe, expect, it } from "vitest";
import {
  belowCost,
  ceilDecimalToRupiah,
  estimatedMarginPercent,
  factorForUnit,
  floorRupiah,
  formatPercent,
} from "./pricingMath";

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

describe("pricingMath", () => {
  it("membulatkan batas bawah ke atas dan membandingkan faktor secara eksak", () => {
    expect(ceilDecimalToRupiah("5.01")).toBe("6");
    expect(floorRupiah("100", "1.00000001")).toBe("101");
    expect(belowCost("100", "100", "1")).toBe(false);
    expect(belowCost("100", "100", "1.00000001")).toBe(true);
    expect(belowCost("1", null, "1")).toBe(false);
  });

  it("mengambil faktor satuan dasar atau konversi tanpa floating point", () => {
    expect(factorForUnit("unit-1", product, [])).toBe("1");
    expect(
      factorForUnit("unit-2", product, [
        {
          id: "conversion-1",
          product_id: "product-1",
          unit_id: "unit-2",
          factor_to_base: "0.001",
        },
      ]),
    ).toBe("0.001");
    expect(factorForUnit("unit-3", product, [])).toBeNull();
  });

  it("memperkirakan margin dan memformat persentase", () => {
    expect(estimatedMarginPercent("1250", "1000", "1")).toBe("20,00%");
    expect(estimatedMarginPercent("500", "1000", "1")).toBe("-100,00%");
    expect(estimatedMarginPercent("", "1000", "1")).toBeNull();
    expect(formatPercent("10.5")).toBe("10,5%");
  });
});
