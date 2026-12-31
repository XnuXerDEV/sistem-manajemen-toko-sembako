import { Link } from "react-router-dom";
import { Eye } from "lucide-react";
import type { SaleVoidListItem } from "../../services/saleReturnService";
import { formatDateTimeWIB, formatRupiah } from "../../utils/formatters";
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

export function VoidsTable({ items }: { items: SaleVoidListItem[] }) {
  return (
    <>
      <div className={tableShellClass}>
        <table className="w-full border-collapse text-left text-sm">
          <thead className={tableHeadClass}>
            <tr>
              {["Nomor", "Waktu", "Oleh", "Nilai", "Alasan"].map((heading) => (
                <th key={heading} scope="col" className={thClass}>
                  {heading}
                </th>
              ))}
              <th scope="col" className={stickyHeadClass}>
                Aksi
              </th>
            </tr>
          </thead>
          <tbody className="divide-y divide-outline-variant">
            {items.map((item) => (
              <tr
                key={item.voidId}
                className="group hover:bg-surface-container-low"
              >
                <td className={tdClass}>
                  <Link
                    to={`/penjualan/dibatalkan/${item.voidId}`}
                    className="inline-flex min-h-11 items-center font-mono text-xs font-semibold text-primary underline-offset-2 hover:underline lg:min-h-0 whitespace-nowrap"
                  >
                    {item.voidNumber}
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
                  <DateTimeCell value={item.voidedAt} />
                </td>
                <td className={`${tdClass} break-words`}>
                  {item.voidedByName}
                </td>
                <td className={`${tdClass} font-semibold tabular-nums`}>
                  <span className="whitespace-nowrap">
                    {formatRupiah(item.totalFinal)}
                  </span>
                </td>
                <td className={tdClass}>
                  <p
                    className="line-clamp-2 break-words text-sm text-on-surface"
                    title={item.reason}
                  >
                    {item.reason}
                  </p>
                </td>
                <td className={stickyCellClass}>
                  <div className="flex justify-center">
                    <TableActionLink
                      to={`/penjualan/dibatalkan/${item.voidId}`}
                      label={`Lihat detail pembatalan ${item.voidNumber}`}
                      title="Lihat detail pembatalan"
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
        {items.map((item) => (
          <li key={item.voidId}>
            <article className={cardSurfaceClass}>
              <div className="flex flex-wrap items-start justify-between gap-2">
                <div className="min-w-0">
                  <h2 className="font-mono text-sm font-semibold text-on-surface">
                    {item.voidNumber}
                  </h2>
                  <p className="mt-0.5 text-xs tabular-nums text-on-surface-variant">
                    {formatDateTimeWIB(item.voidedAt)} · Penjualan{" "}
                    {item.saleNumber}
                  </p>
                  <p className="mt-0.5 text-xs text-on-surface-variant">
                    Oleh {item.voidedByName}
                  </p>
                </div>
                <StatusBadge kind="error">Dibatalkan</StatusBadge>
              </div>
              <p className="text-sm text-on-surface">
                Alasan: {item.reason}
              </p>
              <dl className="grid grid-cols-2 gap-2 border-t border-outline-variant pt-2.5 text-sm">
                <div>
                  <dt className="text-xs text-on-surface-variant">
                    Nilai transaksi
                  </dt>
                  <dd className="mt-0.5 font-semibold tabular-nums text-on-surface">
                    {formatRupiah(item.totalFinal)}
                  </dd>
                </div>
                <div>
                  <dt className="text-xs text-on-surface-variant">
                    Tunai dikembalikan
                  </dt>
                  <dd className="mt-0.5 tabular-nums text-on-surface">
                    {formatRupiah(item.cashRefund)}
                  </dd>
                </div>
                <div>
                  <dt className="text-xs text-on-surface-variant">
                    Non-tunai dikembalikan
                  </dt>
                  <dd className="mt-0.5 tabular-nums text-on-surface">
                    {formatRupiah(item.nonCashRefund)}
                  </dd>
                </div>
                <div>
                  <dt className="text-xs text-on-surface-variant">
                    Piutang dibatalkan
                  </dt>
                  <dd className="mt-0.5 tabular-nums text-on-surface">
                    {formatRupiah(item.creditCancelled)}
                  </dd>
                </div>
              </dl>
              <Link
                to={`/penjualan/dibatalkan/${item.voidId}`}
                className={cardActionClass}
              >
                <Eye aria-hidden="true" size={17} />
                Lihat Detail
              </Link>
            </article>
          </li>
        ))}
      </ul>
    </>
  );
}
