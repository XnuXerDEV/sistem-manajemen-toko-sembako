import { describe, expect, it } from "vitest";
import { APP_MENU, getMenuItem, getMenuItemsForRole } from "./menu";

describe("menu berbasis peran", () => {
  it("menampilkan pelanggan untuk kasir tanpa memberi akses ke modul manajemen", () => {
    const cashierMenu = getMenuItemsForRole("CASHIER");

    expect(cashierMenu.map(({ id }) => id)).toEqual([
      "home",
      "cashier",
      "customers",
    ]);
    expect(cashierMenu.some(({ id }) => id === "special-prices")).toBe(false);
    for (const id of ["products", "suppliers", "special-prices"] as const) {
      expect(getMenuItem(id).roles).not.toContain("CASHIER");
    }
  });

  it("menyimpan modul masa depan tetapi tidak menampilkannya", () => {
    for (const id of ["special-prices", "stock", "purchases", "receivables", "reports"]) {
      expect(APP_MENU.find((item) => item.id === id)?.available).toBe(false);
      expect(getMenuItemsForRole("OWNER").some((item) => item.id === id)).toBe(
        false,
      );
    }

    expect(getMenuItemsForRole("ADMIN").map(({ id }) => id)).toContain("products");
    expect(getMenuItemsForRole("ADMIN").map(({ id }) => id)).toContain("suppliers");
    expect(getMenuItem("customers").roles).toContain("CASHIER");
  });
});
