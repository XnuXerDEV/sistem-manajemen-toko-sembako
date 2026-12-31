import { useState } from "react";
import {
  Banknote,
  BookOpen,
  CreditCard,
  Home,
  KeyRound,
  LogOut,
  Menu,
  Package,
  Settings,
  ShoppingCart,
  Store,
  Truck,
  Users,
  Wallet,
} from "lucide-react";
import { NavLink, Outlet, useNavigate } from "react-router-dom";
import { useAuth } from "../auth/useAuth";
import type { RoleCode } from "../auth/types";
import { useConnectionIndicator } from "./connectionContext";
import { Button } from "./ui/Button";
import { Modal } from "./ui/Modal";
import { StatusBadge } from "./ui/StatusBadge";
import { getMenuItemsForRole, type AppMenuItem } from "../navigation/menu";

const ROLE_BADGE: Record<RoleCode, string> = {
  OWNER: "Pemilik",
  ADMIN: "Admin",
  CASHIER: "Kasir",
};

const MENU_ICONS = {
  home: Home,
  products: Package,
  suppliers: Truck,
  customers: Users,
  cashier: ShoppingCart,
  kas: Banknote,
  sales: CreditCard,
  management: Settings,
  "special-prices": Wallet,
  stock: Package,
  purchases: ShoppingCart,
  receivables: Wallet,
  ledger: BookOpen,
  reports: Settings,
  settings: Settings,
  pin: KeyRound,
} as const;

function NavigationLinks({
  items,
  onNavigate,
}: {
  items: AppMenuItem[];
  onNavigate?: () => void;
}) {
  return (
    <nav aria-label="Navigasi utama" className="flex flex-col gap-1">
      {items.map((item) => {
        const Icon = MENU_ICONS[item.icon];
        return (
          <NavLink
            key={item.id}
            to={item.path}
            end={item.path === "/"}
            onClick={onNavigate}
            className={({ isActive }) =>
              [
                "flex min-h-11 items-center gap-3 rounded-sm px-3 text-sm font-medium transition-colors duration-100",
                isActive
                  ? "bg-secondary-container text-on-secondary-container"
                  : "text-on-surface-variant hover:bg-surface-container-low",
              ].join(" ")
            }
          >
            <Icon aria-hidden="true" size={19} />
            <span>{item.label}</span>
          </NavLink>
        );
      })}
    </nav>
  );
}

export function AppShell() {
  const { user, logout } = useAuth();
  const navigate = useNavigate();
  const { browserOnline, status } = useConnectionIndicator();
  const [drawerOpen, setDrawerOpen] = useState(false);

  if (!user) return <Outlet />;

  const handleLogout = async () => {
    try {
      await logout();
    } catch {
      // logout() sudah mengatur status menjadi tidak terautentikasi sebelum
      // galat diteruskan; tetap arahkan ke halaman masuk.
    } finally {
      navigate("/login");
    }
  };

  const visibleItems = getMenuItemsForRole(user.role);
  const isCashier = user.role === "CASHIER";
  const isDisconnected = status !== "online";
  const connectionKind = isDisconnected
    ? "error"
    : browserOnline
      ? "success"
      : "neutral";
  const connectionLabel = isDisconnected
    ? "Terputus"
    : browserOnline
      ? "Terhubung"
      : "Memeriksa";

  return (
    <div className="flex min-h-screen bg-background">
      <aside className="hidden w-64 shrink-0 flex-col border-r border-outline-variant bg-surface-container-lowest p-4 lg:flex">
        <div className="mb-8 flex items-center gap-3 px-2">
          <span className="inline-flex size-10 items-center justify-center rounded-sm bg-primary text-on-primary">
            <Store aria-hidden="true" size={22} />
          </span>
          <div className="min-w-0">
            <p className="truncate font-semibold text-on-surface">Toko Sembako</p>
            <p className="text-xs text-on-surface-variant">
              {isCashier ? "Panel Kasir" : "Panel Manajemen"}
            </p>
          </div>
        </div>
        <NavigationLinks items={visibleItems} />
        <div className="mt-auto border-t border-outline-variant pt-4 text-xs text-on-surface-variant">
          Akses sesuai peran {ROLE_BADGE[user.role]}
        </div>
      </aside>

      <div className="flex min-w-0 flex-1 flex-col">
        <header className="sticky top-0 z-20 border-b border-outline-variant bg-surface-container-lowest px-4 sm:px-6">
          <div className="flex min-h-16 w-full flex-wrap items-center gap-3 py-2">
            {!isCashier ? (
              <Button
                variant="icon"
                icon={<Menu aria-hidden="true" size={21} />}
                iconOnly
                aria-label="Buka menu navigasi"
                className="lg:hidden"
                onClick={() => setDrawerOpen(true)}
              />
            ) : null}

            <div className="flex min-w-0 flex-1 items-center gap-3">
              <span className="inline-flex size-9 shrink-0 items-center justify-center rounded-sm bg-primary text-on-primary lg:hidden">
                <Store aria-hidden="true" size={19} />
              </span>
              <span className="truncate font-semibold text-on-surface">
                Toko Sembako
              </span>
              <StatusBadge kind={connectionKind} className="shrink-0">
                {connectionLabel}
              </StatusBadge>
            </div>

            {isCashier ? (
              <Button
                variant="icon"
                icon={<LogOut aria-hidden="true" size={19} />}
                iconOnly
                aria-label="Keluar"
                className="lg:hidden"
                onClick={() => void handleLogout()}
              />
            ) : null}

            <div className="hidden items-center gap-4 lg:flex">
              <div className="text-right">
                <p className="text-sm font-semibold text-on-surface">
                  {user.fullName}
                </p>
                <p className="text-xs text-on-surface-variant">
                  {ROLE_BADGE[user.role]}
                </p>
              </div>
              <Button
                variant="outlined"
                icon={<LogOut aria-hidden="true" size={17} />}
                onClick={() => void handleLogout()}
              >
                Keluar
              </Button>
            </div>

            {!isCashier ? (
              <div className="flex basis-full items-center justify-between border-t border-outline-variant pt-2 lg:hidden">
                <div>
                  <p className="text-sm font-semibold text-on-surface">
                    {user.fullName}
                  </p>
                  <p className="text-xs text-on-surface-variant">
                    {ROLE_BADGE[user.role]}
                  </p>
                </div>
                <Button
                  variant="icon"
                  icon={<LogOut aria-hidden="true" size={19} />}
                  iconOnly
                  aria-label="Keluar"
                  onClick={() => void handleLogout()}
                />
              </div>
            ) : null}
          </div>
        </header>

        <main className="mx-auto w-full max-w-[1440px] flex-1 px-4 py-6 pb-24 sm:px-6 lg:pb-8">
          <Outlet />
        </main>

        {isCashier ? (
          <nav
            aria-label="Navigasi kasir"
            className="fixed inset-x-0 bottom-0 z-30 flex border-t border-outline-variant bg-surface-container-lowest px-3 pb-[max(0.5rem,env(safe-area-inset-bottom))] pt-2 lg:hidden"
          >
            {visibleItems.map((item) => {
              const Icon = MENU_ICONS[item.icon];
              return (
                <NavLink
                  key={item.id}
                  to={item.path}
                  end={item.path === "/"}
                  className={({ isActive }) =>
                    [
                      "flex min-h-11 flex-1 flex-col items-center justify-center gap-1 rounded-sm text-xs font-medium",
                      isActive
                        ? "text-primary"
                        : "text-on-surface-variant",
                    ].join(" ")
                  }
                >
                  <Icon aria-hidden="true" size={20} />
                  {item.label}
                </NavLink>
              );
            })}
          </nav>
        ) : null}
      </div>

      <Modal
        open={drawerOpen}
        onClose={() => setDrawerOpen(false)}
        title="Toko Sembako"
        description={`Navigasi ${ROLE_BADGE[user.role]}`}
        variant="drawer"
      >
        <NavigationLinks
          items={visibleItems}
          onNavigate={() => setDrawerOpen(false)}
        />
        <Button
          variant="outlined"
          icon={<LogOut aria-hidden="true" size={18} />}
          className="mt-6 w-full"
          onClick={() => void handleLogout()}
        >
          Keluar
        </Button>
      </Modal>
    </div>
  );
}
