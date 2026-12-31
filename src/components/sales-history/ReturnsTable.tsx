import { Link } from "react-router-dom";
import { Eye } from "lucide-react";
import type { SaleReturnListItem } from "../../services/saleReturnService";
import { formatDateTimeWIB, formatRupiah } from "../../utils/formatters";
import { isPositiveMoney, methodLabel } from "../../pages/saleReturnShared";
import { StatusBadge } from "../ui/StatusBadge";
import {
  DateTimeCell,
  TableActionLink,
  cardActionClass,
  cardSurfaceClass,
  mobileCardListClass,
  stickyCellClass,
  stickyHeadClass,
  tableHeadClass,
  tableShellClass,
  tdClass,
  thClass,
} from "./HistoryTableParts";

function ReturnBreakdown({
  item,
  compact = false,
}: {
  item: SaleReturnListItem;
  compact?: boolean;
}) {
  const rows = [
    isPositiveMoney(item.creditReduction)
      ? { label: "Piutang dikurangi", amount: item.creditReduction }
      : null,
    isPositiveMoney(item.payoutAmount)
      ? { label: "Dibayar keluar", amount: item.payoutAmount }
      : null,
  ].filter(
    (row): row is { label: string; amount: string } => row !== null,
  );

  if (rows.length === 0) {
    if (compact) return null;
    return <span className="text-xs text-on-surface-variant">—</span>;
  }

  if (compact) {
    return (
      <>
        {rows.map((row) => (
          <div key={row.label}>
            <dt className="text-xs text-on-surface-variant">{row.label}</dt>
            <dd className="mt-0.5 tabular-nums text-on-surface">
              {formatRupiah(row.amount)}
            </dd>
          </div>
        ))}
      </>
    );
  }

  return (
    <div className="space-y-0.5 text-xs text-on-surface-variant">
      {rows.map((row) => (
        <div key={row.label}>
          <span>{row.label} </span>
          <span className="whitespace-nowrap font-medium tabular-nums text-on-surface">
            {formatRupiah(row.amount)}
          </span>
        </div>
      ))}
    </div>
  );
}

export function ReturnsTable({
  items,
  isCashier,
}: {
  items: SaleReturnListItem[];
  isCashier: boolean;
}) {
  return (
    <>
      <div className={tableShellClass}>
        <table className="w-full border-collapse text-left text-sm">
          <thead className={tableHeadClass}>
            <tr>
              {["Nomor", "Waktu", "Oleh", "Nilai", "Rincian"].map(
                (heading) => (
                  <th key={heading} scope="col" className={thClass}>
                    {heading}
                  </th>
                ),
              )}
              {!isCashier ? (
                <th scope="col" className={thClass}>
                  Kerugian
                </th>
              ) : null}
              <th scope="col" className={stickyHeadClass}>
                Aksi
              </th>
            </tr>
          </thead>
          <tbody className="divide-y divide-outline-variant">
            {items.map((item) => (
              <tr
                key={item.returnId}
                className="group hover:bg-surface-container-low"
              >
                <td className={tdClass}>
                  <Link
                    to={`/penjualan/retur/${item.returnId}`}
                    className="inline-flex min-h-11 items-center font-mono text-xs font-semibold text-primary underline-offset-2 hover:underline lg:min-h-0 whitespace-nowrap"
                  >
                    {item.returnNumber}
                  </Link>
                  <div className="mt-0.5 text-xs text-on-surface-variant">
                    <span className="sr-only">Penjualan: </span>
                    <Link
                      to={`/penjualan/${item.saleId}`}
                      className="font-mono font-semibold text-primary underline-offset-2 hover:underline whitespace-nowrap"
                    >
                      {item.saleNumber}
                    </Link>
                  </div>
                </td>
                <td className={tdClass}>
                  <DateTimeCell value={item.returnedAt} />
                </td>
                <td className={`${tdClass} break-words`}>
                  {item.returnedByName}
                </td>
                <td className={`${tdClass} tabular-nums`}>
                  <span className="block whitespace-nowrap font-semibold">
                    {formatRupiah(item.refundTotal)}
                  </span>
                  <span className="mt-0.5 block text-xs text-on-surface-variant">
                    {methodLabel(item.refundMethod)}
                  </span>
                </td>
                <td className={tdClass}>
                  <ReturnBreakdown item={item} />
                </td>
                {!isCashier ? (
                  <td
                    className={`${tdClass} whitespace-nowrap font-semibold tabular-nums text-error`}
                  >
                    {item.lossAmount !== null
                      ? formatRupiah(item.lossAmount)
                      : "—"}
                  </td>
                ) : null}
                <td className={stickyCellClass}>
                  <div className="flex justify-center">
                    <TableActionLink
                      to={`/penjualan/retur/${item.returnId}`}
                      label={`Lihat detail retur ${item.returnNumber}`}
                      title="Lihat detail retur"
                    >
                      <Eye aria-hidden="true" size={15} />
                    </TableActionLink>
                  </div>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      <ul role="list" className={mobileCardListClass}>
        {items.map((item) => {
          const hasBreakdown =
            isPositiveMoney(item.creditReduction) ||
            isPositiveMoney(item.payoutAmount);
          return (
            <li key={item.returnId}>
              <article className={cardSurfaceClass}>
                <div className="flex flex-wrap items-start justify-between gap-2">
                  <div className="min-w-0">
                    <h2 className="font-mono text-sm font-semibold text-on-surface">
                      {item.returnNumber}
                    </h2>
                    <p className="mt-0.5 text-xs tabular-nums text-on-surface-variant">
                      {formatDateTimeWIB(item.returnedAt)} · Penjualan{" "}
                      {item.saleNumber}
                    </p>
                    <p className="mt-0.5 text-xs text-on-surface-variant">
                      Oleh {item.returnedByName}
                    </p>
                  </div>
                  <StatusBadge kind="neutral">
                    {methodLabel(item.refundMethod)}
                  </StatusBadge>
                </div>
                <dl className="grid grid-cols-2 gap-2 border-t border-outline-variant pt-2.5 text-sm">
                  <div>
                    <dt className="text-xs text-on-surface-variant">
                      Nilai retur
                    </dt>
                    <dd className="mt-0.5 font-semibold tabular-nums text-on-surface">
                      {formatRupiah(item.refundTotal)}
                    </dd>
                  </div>
                  {hasBreakdown ? (
                    <ReturnBreakdown item={item} compact />
                  ) : null}
                  {!isCashier && item.lossAmount !== null ? (
                    <div>
                      <dt className="text-xs text-on-surface-variant">
                        Kerugian
                      </dt>
                      <dd className="mt-0.5 font-semibold tabular-nums text-error">
                        {formatRupiah(item.lossAmount)}
                      </dd>
                    </div>
                  ) : null}
                </dl>
                <Link
                  to={`/penjualan/retur/${item.returnId}`}
                  className={cardActionClass}
                >
                  <Eye aria-hidden="true" size={17} />
                  Lihat Detail
                </Link>
              </article>
            </li>
          );
        })}
      </ul>
    </>
  );
}
