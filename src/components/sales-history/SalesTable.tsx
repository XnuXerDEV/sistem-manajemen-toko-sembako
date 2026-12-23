import { Link } from "react-router-dom";
import { Ban, Eye, RotateCcw } from "lucide-react";
import type { SaleListItem } from "../../services/saleService";
import { formatDateTimeWIB, formatRupiah } from "../../utils/formatters";
import { isPositiveMoney } from "../../pages/saleReturnShared";
import { StatusBadge } from "../ui/StatusBadge";
import {
  CardSaleActionLinks,
  PaymentBadges,
  TableActionLink,
  canActOnSale,
  cardActionClass,
  cardSurfaceClass,
  mobileCardListClass,
  returnStatusBadge,
  stickyCellClass,
  stickyHeadClass,
  tableActionGroupClass,
  tableHeadClass,
  tableShellClass,
  tdClass,
  thClass,
  DateTimeCell,
} from "./HistoryTableParts";

const HEADINGS = ["Nomor", "Waktu", "Kasir / Pelanggan", "Total", "Pembayaran"];

export function SalesTable({
  items,
  isCashier,
  userId,
}: {
  items: SaleListItem[];
  isCashier: boolean;
  userId: string | null;
}) {
  return (
    <>
      <div className={tableShellClass}>
        <table className="w-full border-collapse text-left text-sm">
          <thead className={tableHeadClass}>
            <tr>
              {HEADINGS.map((heading) => (
                <th key={heading} scope="col" className={thClass}>
                  {heading}
                </th>
              ))}
              {!isCashier ? (
                <th scope="col" className={thClass}>
                  Laba Kotor
                </th>
              ) : null}
              <th scope="col" className={stickyHeadClass}>
                Aksi
              </th>
            </tr>
          </thead>
          <tbody className="divide-y divide-outline-variant">
            {items.map((item) => {
              const returnBadge = returnStatusBadge(item.returnStatus);
              const canAct = canActOnSale(item, isCashier, userId);
              return (
                <tr
                  key={item.saleId}
                  className="group hover:bg-surface-container-low"
                >
                  <td className={tdClass}>
                    <Link
                      to={`/penjualan/${item.saleId}`}
                      className="inline-flex min-h-11 items-center font-mono text-xs font-semibold text-primary underline-offset-2 hover:underline lg:min-h-0 whitespace-nowrap"
                    >
                      {item.saleNumber}
                    </Link>
                    {item.status === "VOIDED" || returnBadge ? (
                      <div className="mt-1 flex flex-wrap gap-1">
                        {item.status === "VOIDED" ? (
                          <StatusBadge kind="error">Dibatalkan</StatusBadge>
                        ) : null}
                        {returnBadge}
                      </div>
                    ) : null}
                  </td>
                  <td className={tdClass}>
                    <DateTimeCell value={item.soldAt} />
                  </td>
                  <td className={`${tdClass} break-words`}>
                    <div className="text-sm text-on-surface">
                      <span className="sr-only">Kasir: </span>
                      {item.cashierUserName}
                    </div>
                    <div className="mt-0.5 text-xs text-on-surface-variant">
                      <span className="sr-only">Pelanggan: </span>
                      <span>{item.customerName ?? "Umum"}</span>
                    </div>
                  </td>
                  <td className={`${tdClass} font-semibold tabular-nums`}>
                    <span className="whitespace-nowrap">
                      {formatRupiah(item.totalFinal)}
                    </span>
                  </td>
                  <td className={tdClass}>
                    <PaymentBadges item={item} />
                  </td>
                  {!isCashier ? (
                    <td className={`${tdClass} tabular-nums`}>
                      <span className="whitespace-nowrap font-semibold">
                        {item.grossProfit !== null
                          ? formatRupiah(item.grossProfit)
                          : "—"}
                      </span>
                    </td>
                  ) : null}
                  <td className={stickyCellClass}>
                    <div className={tableActionGroupClass}>
                      <TableActionLink
                        to={`/penjualan/${item.saleId}`}
                        label={`Lihat detail penjualan ${item.saleNumber}`}
                        title="Lihat detail"
                      >
                        <Eye aria-hidden="true" size={15} />
                      </TableActionLink>
                      {canAct ? (
                        <>
                          <TableActionLink
                            to={`/penjualan/${item.saleId}/retur`}
                            label={`Retur penjualan ${item.saleNumber}`}
                            title="Retur barang"
                          >
                            <RotateCcw aria-hidden="true" size={15} />
                          </TableActionLink>
                          <TableActionLink
                            to={`/penjualan/${item.saleId}/batal`}
                            label={`Batalkan penjualan ${item.saleNumber}`}
                            title="Batalkan transaksi"
                          >
                            <Ban aria-hidden="true" size={15} />
                          </TableActionLink>
                        </>
                      ) : null}
                    </div>
                  </td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>

      <ul role="list" className={mobileCardListClass}>
        {items.map((item) => {
          const returnBadge = returnStatusBadge(item.returnStatus);
          return (
            <li key={item.saleId}>
              <article className={cardSurfaceClass}>
                <div className="flex flex-wrap items-start justify-between gap-2">
                  <div className="min-w-0">
                    <h2 className="font-mono text-sm font-semibold text-on-surface">
                      {item.saleNumber}
                    </h2>
                    <p className="mt-0.5 text-xs tabular-nums text-on-surface-variant">
                      {formatDateTimeWIB(item.soldAt)}
                    </p>
                    <p className="mt-0.5 text-xs text-on-surface-variant">
                      Kasir: {item.cashierUserName}
                    </p>
                    <p className="mt-0.5 text-xs text-on-surface-variant">
                      Pelanggan: {item.customerName ?? "Umum"}
                    </p>
                  </div>
                  <div className="flex flex-wrap gap-1">
                    {item.status === "VOIDED" ? (
                      <StatusBadge kind="error">Dibatalkan</StatusBadge>
                    ) : null}
                    {returnBadge}
                    {isPositiveMoney(item.creditAmount) ? (
                      <StatusBadge kind="warning">Kredit</StatusBadge>
                    ) : null}
                    {!isCashier && item.hasBelowCost ? (
                      <StatusBadge kind="warning">Di bawah modal</StatusBadge>
                    ) : null}
                  </div>
                </div>
                <dl className="grid grid-cols-2 gap-2 border-t border-outline-variant pt-2.5 text-sm">
                  <div>
                    <dt className="text-xs text-on-surface-variant">Total</dt>
                    <dd className="mt-0.5 font-semibold tabular-nums">
                      {formatRupiah(item.totalFinal)}
                    </dd>
                  </div>
                  <div>
                    <dt className="text-xs text-on-surface-variant">Kredit</dt>
                    <dd className="mt-0.5 tabular-nums">
                      {formatRupiah(item.creditAmount)}
                    </dd>
                  </div>
                  {isPositiveMoney(item.receivableRemaining) ? (
                    <div>
                      <dt className="text-xs text-on-surface-variant">
                        Piutang
                      </dt>
                      <dd className="mt-0.5 font-semibold tabular-nums text-warning">
                        {formatRupiah(item.receivableRemaining ?? "0")}
                      </dd>
                    </div>
                  ) : null}
                  {!isCashier ? (
                    <div>
                      <dt className="text-xs text-on-surface-variant">
                        Laba Kotor
                      </dt>
                      <dd className="mt-0.5 tabular-nums">
                        {item.grossProfit !== null
                          ? formatRupiah(item.grossProfit)
                          : "—"}
                      </dd>
                    </div>
                  ) : null}
                </dl>
                <Link
                  to={`/penjualan/${item.saleId}`}
                  className={cardActionClass}
                >
                  <Eye aria-hidden="true" size={17} />
                  Lihat Detail
                </Link>
                <CardSaleActionLinks
                  item={item}
                  isCashier={isCashier}
                  userId={userId}
                />
              </article>
            </li>
          );
        })}
      </ul>
    </>
  );
}
