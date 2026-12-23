import type { ReactNode } from "react";
import { Link } from "react-router-dom";
import { StatusBadge } from "../ui/StatusBadge";
import { formatDateTimeWIB, formatRupiah } from "../../utils/formatters";
import { isPositiveMoney } from "../../pages/saleReturnShared";
import type { SaleListItem } from "../../services/saleService";

export const mobileCardListClass = "space-y-2.5 lg:hidden";
export const cardSurfaceClass =
  "space-y-2.5 rounded-md border border-outline-variant bg-surface-container-lowest p-3.5";
export const cardActionClass =
  "inline-flex min-h-11 w-full items-center justify-center gap-1.5 rounded-sm border border-outline-variant bg-surface-container-lowest px-3 text-sm font-semibold text-on-surface hover:bg-surface-container-low lg:min-h-0";
export const tableShellClass =
  "hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block";
export const tableHeadClass =
  "bg-surface-container-low text-xs text-on-surface-variant";
export const thClass = "px-3 py-2 font-medium";
export const tdClass = "px-3 py-2 align-top";
export const stickyHeadClass =
  "sticky right-0 w-32 min-w-32 bg-surface-container-lowest px-3 py-2 text-center font-medium shadow-[-6px_0_8px_-6px_rgba(0,0,0,0.14)]";
export const stickyCellClass =
  "sticky right-0 w-32 min-w-32 bg-surface-container-lowest px-3 py-2 align-top shadow-[-6px_0_8px_-6px_rgba(0,0,0,0.14)] group-hover:bg-surface-container-low";
export const tableActionGroupClass = "flex flex-wrap items-center justify-center gap-1";

export function returnStatusBadge(
  returnStatus: string | null | undefined,
): React.ReactElement | null {
  if (!returnStatus || returnStatus === "NONE") return null;
  if (returnStatus === "PARTIAL") {
    return <StatusBadge kind="warning">Retur sebagian</StatusBadge>;
  }
  if (returnStatus === "FULL") {
    return <StatusBadge kind="neutral">Retur penuh</StatusBadge>;
  }
  return null;
}

export function DateTimeCell({ value }: { value: string }) {
  const [datePart, timePart] = formatDateTimeWIB(value).split(", ");
  return (
    <div className="tabular-nums">
      <span className="block">{datePart}</span>
      <span className="block text-xs text-on-surface-variant">
        {timePart}
      </span>
    </div>
  );
}

function PaymentBadge({ label, amount }: { label: string; amount: string }) {
  return (
    <span className="inline-flex items-center gap-1 rounded-full bg-surface-container-high px-2 py-0.5 text-xs font-medium text-on-surface">
      <span>{label}</span>{" "}
      <span className="whitespace-nowrap tabular-nums">
        {formatRupiah(amount)}
      </span>
    </span>
  );
}

export function PaymentBadges({ item }: { item: SaleListItem }) {
  const entries = [
    { label: "Tunai", amount: item.cashAmount },
    { label: "QRIS", amount: item.qrisAmount },
    { label: "Transfer", amount: item.transferAmount },
    { label: "Kredit", amount: item.creditAmount },
  ].filter(
    (entry): entry is { label: string; amount: string } =>
      entry.amount !== null && isPositiveMoney(entry.amount),
  );

  if (entries.length === 0) {
    return <span className="text-xs text-on-surface-variant">—</span>;
  }

  return (
    <div className="flex flex-wrap gap-1">
      {entries.map((entry) => (
        <PaymentBadge
          key={entry.label}
          label={entry.label}
          amount={entry.amount}
        />
      ))}
    </div>
  );
}

export function canActOnSale(
  item: SaleListItem,
  isCashier: boolean,
  userId: string | null,
): boolean {
  if (item.status !== "POSTED") return false;
  if (!isCashier) return true;
  return item.cashierUserId === userId;
}

export function CardSaleActionLinks({
  item,
  isCashier,
  userId,
}: {
  item: SaleListItem;
  isCashier: boolean;
  userId: string | null;
}) {
  if (!canActOnSale(item, isCashier, userId)) return null;
  return (
    <div className="grid grid-cols-1 gap-2 sm:grid-cols-2">
      <Link
        to={`/penjualan/${item.saleId}/retur`}
        className={cardActionClass}
      >
        Retur Barang
      </Link>
      <Link
        to={`/penjualan/${item.saleId}/batal`}
        className={cardActionClass}
      >
        Batalkan Transaksi
      </Link>
    </div>
  );
}

export function TableActionLink({
  to,
  label,
  title,
  children,
}: {
  to: string;
  label: string;
  title: string;
  children: ReactNode;
}) {
  return (
    <Link
      to={to}
      aria-label={label}
      title={title}
      className="inline-flex min-h-11 min-w-11 items-center justify-center rounded-sm border border-outline-variant bg-surface-container-lowest text-on-surface hover:bg-surface-container-low lg:size-7 lg:min-h-0 lg:min-w-0"
    >
      {children}
    </Link>
  );
}
