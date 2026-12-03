import { Outlet, NavLink, useNavigate } from "react-router-dom";
import { useAuth } from "../auth/useAuth";
import type { RoleCode } from "../auth/types";

const ROLE_BADGE: Record<RoleCode, string> = {
  OWNER: "Pemilik",
  ADMIN: "Admin",
  CASHIER: "Kasir",
};

interface NavItem {
  to: string;
  label: string;
  allow: RoleCode[];
}

// Matriks navigasi mencerminkan kontrak server fondasi yang tersedia:
// - sesi kasir dibuka CASHIER (cashier_session_open);
// - area manajemen untuk OWNER/ADMIN (helper is_owner_or_admin).
const NAV_ITEMS: NavItem[] = [
  { to: "/", label: "Beranda", allow: ["OWNER", "ADMIN", "CASHIER"] },
  { to: "/kasir", label: "Kasir", allow: ["CASHIER"] },
  { to: "/admin", label: "Manajemen", allow: ["OWNER", "ADMIN"] },
];

export function AppShell() {
  const { user, logout } = useAuth();
  const navigate = useNavigate();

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

  const visibleItems = NAV_ITEMS.filter(
    (item) => user && item.allow.includes(user.role),
  );

  return (
    <div className="app-frame">
      <header className="app-header">
        <div className="header-inner">
          <div className="header-brand">
            <span className="brand-mark brand-mark--small" aria-hidden="true">
              TS
            </span>
            <span className="header-title">Sistem Manajemen Toko</span>
          </div>

          <nav className="app-nav" aria-label="Navigasi utama">
            {visibleItems.map((item) => (
              <NavLink
                key={item.to}
                to={item.to}
                end={item.to === "/"}
                className={({ isActive }) =>
                  isActive ? "nav-link nav-link--active" : "nav-link"
                }
              >
                {item.label}
              </NavLink>
            ))}
          </nav>

          <div className="header-user">
            {user ? (
              <>
                <div className="header-user-info">
                  <span className="header-user-name">{user.fullName}</span>
                  <span className={`role-badge role-badge--${user.role.toLowerCase()}`}>
                    {ROLE_BADGE[user.role]}
                  </span>
                </div>
                <button type="button" className="btn-ghost" onClick={handleLogout}>
                  Keluar
                </button>
              </>
            ) : null}
          </div>
        </div>
      </header>

      <main className="app-main">
        <Outlet />
      </main>
    </div>
  );
}
