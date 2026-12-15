import { useEffect, useState } from "react";
import { Link, useParams } from "react-router-dom";
import { ArrowLeft } from "lucide-react";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  getPurchase,
  PurchaseServiceError,
  type PurchaseDetail,
} from "../services/purchaseService";
import { formatDateTimeWIB, formatQuantity, formatRupiah } from "../utils/formatters";
import { paymentStatusBadge } from "./PurchasesPage";

function formatDate(value: string): string {
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(value);
  return match ? `${match[3]}-${match[2]}-${match[1]}` : value;
}

export function PurchaseDetailPage() {
  const { purchaseId = "" } = useParams();
  const [detail, setDetail] = useState<PurchaseDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [reload, setReload] = useState(0);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void getPurchase(purchaseId)
      .then((result) => {
        if (active) setDetail(result);
      })
      .catch((err: unknown) => {
        if (active) {
          setError(
            err instanceof PurchaseServiceError
              ? err.message
              : "Gagal memuat detail pembelian.",
          );
        }
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [purchaseId, reload]);

  if (loading) {
    return (
      <section className="mx-auto max-w-5xl space-y-3" role="status" aria-label="Memuat detail pembelian">
        <Skeleton className="h-10 w-64" />
        <Skeleton className="h-32 w-full" />
        <Skeleton className="h-48 w-full" />
      </section>
    );
  }

  if (error || !detail) {
    return (
      <section className="mx-auto max-w-5xl">
        <ErrorState
          description={error ?? "Pembelian tidak ditemukan."}
          onRetry={() => setReload((c) => c + 1)}
        />
      </section>
    );
  }

  const sortedPayments = [...detail.payments].sort((a, b) =>
    a.paidAt.localeCompare(b.paidAt),
  );

  return (
    <section className="mx-auto max-w-5xl space-y-5" aria-labelledby="purchase-detail-title">
      <Link
        to="/pembelian"
        className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
      >
        <ArrowLeft aria-hidden="true" size={17} />
        Kembali ke daftar pembelian
      </Link>

      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h1 id="purchase-detail-title" className="font-mono text-2xl font-semibold text-on-surface">
            {detail.docNumber}
          </h1>
          <p className="mt-1 text-sm text-on-surface-variant tabular-nums">
            {formatDate(detail.purchaseDate)} · Dicatat {formatDateTimeWIB(detail.createdAt)}
          </p>
        </div>
        {paymentStatusBadge(detail.paymentStatus)}
      </div>

      <Card className="grid gap-3 p-4 text-sm sm:grid-cols-2 sm:p-5">
        <div>
          <p className="text-xs text-on-surface-variant">Supplier</p>
          <p className="mt-1 font-semibold">
            {detail.supplierName ?? "-"}
            {detail.supplierIsTemporary ? (
              <span className="ml-2">
                <StatusBadge kind="neutral">Sementara</StatusBadge>
              </span>
            ) : null}
          </p>
        </div>
        <div>
          <p className="text-xs text-on-surface-variant">Nomor nota supplier</p>
          <p className="mt-1 tabular-nums">{detail.supplierInvoice ?? "-"}</p>
        </div>
        <div>
          <p className="text-xs text-on-surface-variant">Lokasi penerimaan</p>
          <p className="mt-1">{detail.locationName}</p>
        </div>
        <div>
          <p className="text-xs text-on-surface-variant">Pelaksana</p>
          <p className="mt-1">{detail.createdByName ?? "-"}</p>
        </div>
        {detail.note ? (
          <div>
            <p className="text-xs text-on-surface-variant">Catatan</p>
            <p className="mt-1">{detail.note}</p>
          </div>
        ) : null}
      </Card>

      <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
        <table className="w-full border-collapse text-left text-sm">
          <thead className="bg-surface-container-low text-xs text-on-surface-variant">
            <tr>
              {["Produk", "Satuan beli", "Jumlah", "Harga beli", "Diskon dialokasikan", "Subtotal bersih", "Jumlah dasar", "HPP", "Batch", "Kedaluwarsa"].map(
                (heading) => (
                  <th key={heading} scope="col" className="px-4 py-3 font-medium">
                    {heading}
                  </th>
                ),
              )}
            </tr>
          </thead>
          <tbody className="divide-y divide-outline-variant">
            {detail.items.map((item) => (
              <tr key={item.purchaseItemId} className="hover:bg-surface-container-low">
                <td className="px-4 py-3">
                  <div className="font-medium">{item.productName}</div>
                  <div className="font-mono text-xs text-on-surface-variant">{item.sku}</div>
                </td>
                <td className="px-4 py-3">{item.unitName}</td>
                <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                  {formatQuantity(item.quantity, item.unitCode)}
                </td>
                <td className="whitespace-nowrap px-4 py-3 tabular-nums">{formatRupiah(item.unitPrice)}</td>
                <td className="whitespace-nowrap px-4 py-3 tabular-nums">{formatRupiah(item.discountAllocated)}</td>
                <td className="whitespace-nowrap px-4 py-3 font-semibold tabular-nums">{formatRupiah(item.lineNet)}</td>
                <td className="whitespace-nowrap px-4 py-3 tabular-nums">{formatQuantity(item.baseQuantity)}</td>
                <td className="whitespace-nowrap px-4 py-3 tabular-nums">{formatRupiah(item.unitCost)}</td>
                <td className="whitespace-nowrap px-4 py-3">
                  <Link
                    to={`/stok/${item.productId}`}
                    className="font-mono text-xs font-semibold text-on-surface underline"
                  >
                    {item.batchCode}
                  </Link>
                </td>
                <td className="whitespace-nowrap px-4 py-3 tabular-nums">{formatDateOrDash(item.expiresAt)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      <div className="space-y-3 lg:hidden">
        {detail.items.map((item) => (
          <Card key={item.purchaseItemId} className="space-y-2 p-4 text-sm">
            <h2 className="font-semibold text-on-surface">{item.productName}</h2>
            <p className="font-mono text-xs text-on-surface-variant">{item.sku}</p>
            <dl className="grid grid-cols-2 gap-3 border-t border-outline-variant pt-3">
              <div>
                <dt className="text-xs text-on-surface-variant">Jumlah beli</dt>
                <dd className="mt-1 tabular-nums">{formatQuantity(item.quantity, item.unitCode)}</dd>
              </div>
              <div>
                <dt className="text-xs text-on-surface-variant">Jumlah dasar</dt>
                <dd className="mt-1 tabular-nums">{formatQuantity(item.baseQuantity)}</dd>
              </div>
              <div>
                <dt className="text-xs text-on-surface-variant">Harga beli</dt>
                <dd className="mt-1 tabular-nums">{formatRupiah(item.unitPrice)}</dd>
              </div>
              <div>
                <dt className="text-xs text-on-surface-variant">HPP</dt>
                <dd className="mt-1 tabular-nums">{formatRupiah(item.unitCost)}</dd>
              </div>
            </dl>
            <p className="text-xs">
              Batch{" "}
              <Link to={`/stok/${item.productId}`} className="font-mono font-semibold underline">
                {item.batchCode}
              </Link>{" "}
              · Kedaluwarsa {formatDateOrDash(item.expiresAt)}
            </p>
          </Card>
        ))}
      </div>

      <Card className="space-y-2 p-4 text-sm sm:p-5">
        <h2 className="font-semibold text-on-surface">Ringkasan angka</h2>
        <dl className="grid gap-2 tabular-nums sm:grid-cols-2">
          <div className="flex justify-between"><dt className="text-on-surface-variant">Subtotal</dt><dd>{formatRupiah(detail.subtotal)}</dd></div>
          <div className="flex justify-between"><dt className="text-on-surface-variant">Diskon</dt><dd>{formatRupiah(detail.discount)}</dd></div>
          <div className="flex justify-between font-semibold"><dt>Total</dt><dd>{formatRupiah(detail.total)}</dd></div>
          <div className="flex justify-between"><dt className="text-on-surface-variant">Dibayar</dt><dd>{formatRupiah(detail.paidTotal)}</dd></div>
          <div className="flex justify-between"><dt className="text-on-surface-variant">Sisa</dt><dd>{formatRupiah(detail.remaining)}</dd></div>
        </dl>
      </Card>

      <Card className="space-y-3 p-4 sm:p-5">
        <h2 className="font-semibold text-on-surface">Riwayat Pembayaran</h2>
        {sortedPayments.length === 0 ? (
          <EmptyState title="Belum ada pembayaran" description="Belum ada pembayaran tercatat untuk pembelian ini." />
        ) : (
          <ul className="space-y-2 text-sm">
            {sortedPayments.map((payment, index) => (
              <li key={payment.paymentId} className="flex flex-wrap items-center justify-between gap-2 border-t border-outline-variant pt-2 tabular-nums">
                <span>
                  {formatDateTimeWIB(payment.paidAt)} · {payment.method === "CASH" ? "Tunai" : "Transfer"} ·{" "}
                  {payment.createdByName ?? "-"}
                  {index === 0 ? (
                    <span className="ml-2">
                      <StatusBadge kind="neutral">Pembayaran awal</StatusBadge>
                    </span>
                  ) : null}
                  {payment.note ? <span className="text-on-surface-variant"> · {payment.note}</span> : null}
                </span>
                <span className="font-semibold">{formatRupiah(payment.amount)}</span>
              </li>
            ))}
          </ul>
        )}
      </Card>
    </section>
  );
}

function formatDateOrDash(value: string | null): string {
  if (!value) return "-";
  return formatDate(value);
}
