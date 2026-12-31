import { describe, expect, it } from "vitest";
import { APP_MENU, getMenuItem, getMenuItemsForRole } from "./menu";

describe("menu berbasis peran", () => {
  it("menampilkan pelanggan untuk kasir tanpa memberi akses ke modul manajemen", () => {
    const cashierMenu = getMenuItemsForRole("CASHIER");

    expect(cashierMenu.map(({ id }) => id)).toEqual([
      "home",
      "cashier",
      "customers",
      "kas",
      "stock",
      "receivables",
      "pin",
    ]);
    expect(cashierMenu.some(({ id }) => id === "special-prices")).toBe(false);
    for (const id of ["products", "suppliers", "special-prices"] as const) {
      expect(getMenuItem(id).roles).not.toContain("CASHIER");
    }
  });

  it("menampilkan menu stok untuk semua peran", () => {
    for (const role of ["OWNER", "ADMIN", "CASHIER"] as const) {
      expect(getMenuItemsForRole(role).map(({ id }) => id)).toContain("stock");
    }
    expect(getMenuItem("stock").available).toBe(true);
    expect(getMenuItem("stock").path).toBe("/stok");
  });

  it("menampilkan menu pembelian hanya untuk pemilik dan admin", () => {
    expect(getMenuItemsForRole("OWNER").map(({ id }) => id)).toContain("purchases");
    expect(getMenuItemsForRole("ADMIN").map(({ id }) => id)).toContain("purchases");
    expect(getMenuItemsForRole("CASHIER").map(({ id }) => id)).not.toContain("purchases");
    expect(getMenuItem("purchases")).toMatchObject({
      available: true,
      path: "/pembelian",
      roles: ["OWNER", "ADMIN"],
    });
  });

  it("menampilkan menu Keuangan hanya untuk pemilik dan admin", () => {
    expect(getMenuItemsForRole("OWNER").map(({ id }) => id)).toContain("ledger");
    expect(getMenuItemsForRole("ADMIN").map(({ id }) => id)).toContain("ledger");
    expect(getMenuItemsForRole("CASHIER").map(({ id }) => id)).not.toContain(
      "ledger",
    );
    expect(getMenuItem("ledger")).toMatchObject({
      label: "Keuangan",
      available: true,
      path: "/keuangan",
      roles: ["OWNER", "ADMIN"],
    });
  });

  it("menampilkan menu Penjualan hanya untuk pemilik dan admin", () => {
    expect(getMenuItemsForRole("OWNER").map(({ id }) => id)).toContain("sales");
    expect(getMenuItemsForRole("ADMIN").map(({ id }) => id)).toContain("sales");
    expect(getMenuItemsForRole("CASHIER").map(({ id }) => id)).not.toContain("sales");
    expect(getMenuItem("sales")).toMatchObject({
      available: true,
      path: "/penjualan",
      roles: ["OWNER", "ADMIN"],
    });
  });

  it("menampilkan kas, piutang, dan atur PIN untuk semua peran", () => {
    for (const role of ["OWNER", "ADMIN", "CASHIER"] as const) {
      const ids = getMenuItemsForRole(role).map(({ id }) => id);
      expect(ids).toContain("kas");
      expect(ids).toContain("receivables");
      expect(ids).toContain("pin");
    }
    expect(getMenuItem("kas")).toMatchObject({
      available: true,
      path: "/kas",
      roles: ["OWNER", "ADMIN", "CASHIER"],
    });
    expect(getMenuItem("receivables")).toMatchObject({
      available: true,
      path: "/piutang",
      roles: ["OWNER", "ADMIN", "CASHIER"],
    });
    expect(getMenuItem("pin")).toMatchObject({
      available: true,
      path: "/akun/pin",
      roles: ["OWNER", "ADMIN", "CASHIER"],
    });
  });

  it("menyimpan modul masa depan tetapi tidak menampilkannya", () => {
    for (const id of ["special-prices", "reports"]) {
      expect(APP_MENU.find((item) => item.id === id)?.available).toBe(false);
      expect(getMenuItemsForRole("OWNER").some((item) => item.id === id)).toBe(
        false,
      );
    }
    expect(APP_MENU.find((item) => item.id === "receivables")?.available).toBe(
      true,
    );

    expect(getMenuItemsForRole("ADMIN").map(({ id }) => id)).toContain("products");
    expect(getMenuItemsForRole("ADMIN").map(({ id }) => id)).toContain("suppliers");
    expect(getMenuItem("customers").roles).toContain("CASHIER");
  });
});
