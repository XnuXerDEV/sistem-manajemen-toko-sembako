import { NavLink } from "react-router-dom";

const ITEMS = [
  { label: "Penjualan", to: "/kasir", end: true },
  { label: "Riwayat", to: "/penjualan", end: false },
  { label: "Pelanggan", to: "/pelanggan", end: false },
  { label: "Piutang", to: "/piutang", end: false },
  { label: "Kas", to: "/kas", end: false },
] as const;

/**
 * Menu khusus kasir di layar operasional: Penjualan, Riwayat, Pelanggan,
 * Piutang, Kas, dan Notifikasi (belum tersedia).
 */
export function CashierNav() {
  return (
    <nav
      aria-label="Menu kasir"
      className="flex flex-wrap items-center gap-1 rounded-md border border-outline-variant bg-surface-container-lowest p-1"
    >
      {ITEMS.map((item) => (
        <NavLink
          key={item.to}
          to={item.to}
          end={item.end}
          className={({ isActive }) =>
            [
              "inline-flex min-h-11 items-center rounded-sm px-3 text-sm font-semibold transition-colors duration-100",
              isActive
                ? "bg-secondary-container text-on-secondary-container"
                : "text-on-surface-variant hover:bg-surface-container-low",
            ].join(" ")
          }
        >
          {item.label}
        </NavLink>
      ))}
      <span
        aria-disabled="true"
        className="inline-flex min-h-11 cursor-not-allowed items-center gap-2 rounded-sm px-3 text-sm font-medium text-on-surface-variant/60"
      >
        Notifikasi
        <span className="rounded-full bg-surface-container-high px-2 py-0.5 text-[11px] font-semibold text-on-surface-variant">
          Belum tersedia
        </span>
      </span>
    </nav>
  );
}
