import { Link } from "react-router-dom";

export function PurchaseTabs({
  active,
}: {
  active: "list" | "payables" | "returns";
}) {
  const base =
    "inline-flex min-h-11 items-center rounded-sm px-4 font-semibold";
  const activeClass = "bg-primary text-on-primary";
  const inactiveClass =
    "border border-outline-variant bg-surface-container-lowest text-on-surface hover:bg-surface-container-low";
  return (
    <nav aria-label="Bagian pembelian" className="flex flex-wrap gap-2">
      <Link
        to="/pembelian"
        aria-current={active === "list" ? "page" : undefined}
        className={`${base} ${active === "list" ? activeClass : inactiveClass}`}
      >
        Pembelian
      </Link>
      <Link
        to="/pembelian/utang"
        aria-current={active === "payables" ? "page" : undefined}
        className={`${base} ${active === "payables" ? activeClass : inactiveClass}`}
      >
        Utang Supplier
      </Link>
      <Link
        to="/pembelian/retur"
        aria-current={active === "returns" ? "page" : undefined}
        className={`${base} ${active === "returns" ? activeClass : inactiveClass}`}
      >
        Retur ke Supplier
      </Link>
    </nav>
  );
}
