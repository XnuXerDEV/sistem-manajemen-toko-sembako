import { ALL_ROLES } from "../auth/types";
import type { RoleCode } from "../auth/types";

type MenuIcon =
  | "home"
  | "products"
  | "suppliers"
  | "customers"
  | "cashier"
  | "kas"
  | "management"
  | "special-prices"
  | "stock"
  | "purchases"
  | "receivables"
  | "ledger"
  | "reports"
  | "settings"
  | "pin"
  | "sales";

type MenuId =
  | "home"
  | "products"
  | "suppliers"
  | "customers"
  | "cashier"
  | "kas"
  | "management"
  | "special-prices"
  | "stock"
  | "purchases"
  | "receivables"
  | "ledger"
  | "reports"
  | "settings"
  | "pin"
  | "sales";

export interface AppMenuItem {
  id: MenuId;
  label: string;
  path: string;
  icon: MenuIcon;
  roles: readonly RoleCode[];
  available: boolean;
}

const MANAGEMENT_ROLES: readonly RoleCode[] = ["OWNER", "ADMIN"];

export const APP_MENU: readonly AppMenuItem[] = [
  {
    id: "home",
    label: "Beranda",
    path: "/",
    icon: "home",
    roles: ALL_ROLES,
    available: true,
  },
  {
    id: "products",
    label: "Produk",
    path: "/produk",
    icon: "products",
    roles: MANAGEMENT_ROLES,
    available: true,
  },
  {
    id: "suppliers",
    label: "Supplier",
    path: "/supplier",
    icon: "suppliers",
    roles: MANAGEMENT_ROLES,
    available: true,
  },
  {
    id: "cashier",
    label: "Kasir",
    path: "/kasir",
    icon: "cashier",
    roles: ALL_ROLES,
    available: true,
  },
  {
    id: "sales",
    label: "Penjualan",
    path: "/penjualan",
    icon: "sales",
    roles: MANAGEMENT_ROLES,
    available: true,
  },
  {
    id: "customers",
    label: "Pelanggan",
    path: "/pelanggan",
    icon: "customers",
    roles: ALL_ROLES,
    available: true,
  },
  {
    id: "kas",
    label: "Kas",
    path: "/kas",
    icon: "kas",
    roles: ALL_ROLES,
    available: true,
  },
  {
    id: "management",
    label: "Manajemen",
    path: "/admin",
    icon: "management",
    roles: MANAGEMENT_ROLES,
    available: true,
  },
  {
    id: "special-prices",
    label: "Harga Khusus",
    path: "/harga-khusus",
    icon: "special-prices",
    roles: MANAGEMENT_ROLES,
    available: false,
  },
  {
    id: "stock",
    label: "Stok",
    path: "/stok",
    icon: "stock",
    roles: ALL_ROLES,
    available: true,
  },
  {
    id: "purchases",
    label: "Pembelian",
    path: "/pembelian",
    icon: "purchases",
    roles: MANAGEMENT_ROLES,
    available: true,
  },
  {
    id: "receivables",
    label: "Piutang",
    path: "/piutang",
    icon: "receivables",
    roles: ALL_ROLES,
    available: true,
  },
  {
    id: "ledger",
    label: "Keuangan",
    path: "/keuangan",
    icon: "ledger",
    roles: MANAGEMENT_ROLES,
    available: true,
  },
  {
    id: "reports",
    label: "Laporan",
    path: "/laporan",
    icon: "reports",
    roles: MANAGEMENT_ROLES,
    available: false,
  },
  {
    id: "settings",
    label: "Pengaturan",
    path: "/pengaturan",
    icon: "settings",
    roles: ["OWNER"],
    available: false,
  },
  {
    id: "pin",
    label: "Atur PIN",
    path: "/akun/pin",
    icon: "pin",
    roles: ALL_ROLES,
    available: true,
  },
];

export function getMenuItemsForRole(role: RoleCode): AppMenuItem[] {
  return APP_MENU.filter((item) => item.available && item.roles.includes(role));
}

export function getMenuItem(id: MenuId): AppMenuItem {
  const item = APP_MENU.find((entry) => entry.id === id);
  if (!item) throw new Error(`Menu item is not configured: ${id}`);
  return item;
}
