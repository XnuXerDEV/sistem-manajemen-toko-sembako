import { useEffect, useMemo, useState } from "react";
import { Link, useParams } from "react-router-dom";
import { ArrowLeft, Wallet } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Modal } from "../components/ui/Modal";
import { SelectField, TextareaField, TextField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  allocateSupplierPayment,
  listSupplierPayableSummary,
  listSupplierPayables,
  listSupplierPayments,
  PurchaseServiceError,
  type PurchasePaymentMethod,
  type SupplierPayableItem,
  type SupplierPaymentAllocateResult,
  type SupplierPaymentListItem,
} from "../services/purchaseService";
import { formatDateTimeWIB, formatRupiah } from "../utils/formatters";
import { usePayloadIdempotencyKey } from "../utils/idempotency";
import { paymentStatusBadge } from "./PurchasesPage";
import { PurchaseTabs } from "./PurchaseTabs";

const PAGE_SIZE = 50;

function message(error: unknown, fallback: string): string {
  return error instanceof PurchaseServiceError ? error.message : fallback;
}

function formatDate(value: string): string {
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(value);
  return match ? `${match[3]}-${match[2]}-${match[1]}` : value;
}

interface AllocationPreviewLine {
  docNumber: string;
  amount: number;
  outcome: "lunas" | "sebagian" | "tidak tersentuh";
}

export function SupplierPayableDetailPage() {
  const { supplierId = "" } = useParams();
  const { user } = useAuth();
  const isAdmin = user?.role === "ADMIN";

  const [supplierName, setSupplierName] = useState<string | null>(null);
  const [purchases, setPurchases] = useState<SupplierPayableItem[]>([]);
  const [previewSource, setPreviewSource] = useState<SupplierPayableItem[]>([]);
  const [total, setTotal] = useState(0);
  const [outstanding, setOutstanding] = useState("0");
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [offset, setOffset] = useState(0);
  const [reload, setReload] = useState(0);

  const [payments, setPayments] = useState<SupplierPaymentListItem[]>([]);
  const [paymentsTotal, setPaymentsTotal] = useState(0);
  const [paymentsLoading, setPaymentsLoading] = useState(true);
  const [paymentsError, setPaymentsError] = useState<string | null>(null);
  const [paymentsOffset, setPaymentsOffset] = useState(0);

  const [amount, setAmount] = useState("");
  const [method, setMethod] = useState<PurchasePaymentMethod>("CASH");
  const [note, setNote] = useState("");
  const [payError, setPayError] = useState<string | null>(null);
  const [paying, setPaying] = useState(false);
  const [confirmOpen, setConfirmOpen] = useState(false);
  const [success, setSuccess] = useState<SupplierPaymentAllocateResult | null>(null);
  const idempotencyKey = usePayloadIdempotencyKey();

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void (async () => {
      const [page, allOpen, summary] = await Promise.all([
        listSupplierPayables({ supplierId, limit: PAGE_SIZE, offset }),
        listSupplierPayables({ supplierId, limit: 200, offset: 0 }),
        listSupplierPayableSummary({ status: "ALL", limit: 200, offset: 0 }),
      ]);
      if (!active) return;
      setPurchases(page.items);
      setTotal(page.total);
      setOutstanding(page.summary.totalOutstanding);
      setPreviewSource(allOpen.items);
      const found = summary.items.find((item) => item.supplierId === supplierId);
      setSupplierName(found?.supplierName ?? null);
    })()
      .catch((err: unknown) => {
        if (active) setError(message(err, "Gagal memuat detail utang supplier."));
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [offset, reload, supplierId]);

  useEffect(() => {
    let active = true;
    setPaymentsLoading(true);
    setPaymentsError(null);
    void listSupplierPayments({ supplierId, limit: PAGE_SIZE, offset: paymentsOffset })
      .then((result) => {
        if (active) {
          setPayments(result.items);
          setPaymentsTotal(result.total);
        }
      })
      .catch((err: unknown) => {
        if (active) setPaymentsError(message(err, "Gagal memuat riwayat pembayaran."));
      })
      .finally(() => {
        if (active) setPaymentsLoading(false);
      });
    return () => {
      active = false;
    };
  }, [paymentsOffset, reload, supplierId]);

  const outstandingNum = Number(outstanding);
  const amountParsed = /^\d+$/.test(amount.trim()) ? Number(amount.trim()) : null;

  const previewLines: AllocationPreviewLine[] = useMemo(() => {
    if (amountParsed === null || amountParsed <= 0) return [];
    let left = amountParsed;
    return previewSource.map((purchase) => {
      const remaining = Number(purchase.remaining);
      const take = Math.max(0, Math.min(remaining, left));
      left -= take;
      return {
        docNumber: purchase.docNumber,
        amount: take,
        outcome: (take === 0
          ? "tidak tersentuh"
          : take >= remaining
            ? "lunas"
            : "sebagian") as AllocationPreviewLine["outcome"],
      };
    });
  }, [amountParsed, previewSource]);

  const touchedCount = previewLines.filter((l) => l.amount > 0).length;

  const openConfirm = () => {
    setPayError(null);
    if (amountParsed === null || amountParsed <= 0) {
      setPayError("Jumlah bayar harus bilangan bulat Rupiah lebih dari 0.");
      return;
    }
    if (amountParsed > outstandingNum) {
      setPayError("Jumlah bayar melebihi total utang supplier.");
      return;
    }
    if (note.trim().length > 500) {
      setPayError("Catatan maksimal 500 karakter.");
      return;
    }
    setConfirmOpen(true);
  };

  const submitAllocate = async () => {
    if (amountParsed === null) return;
    setPaying(true);
    setPayError(null);
    try {
      const payload = {
        supplierId,
        amount: String(amountParsed),
        method,
        note: note.trim() || null,
      };
      const result = await allocateSupplierPayment({
        ...payload,
        idempotencyKey: idempotencyKey.get(payload),
      });
      setSuccess(result);
      idempotencyKey.reset();
      setConfirmOpen(false);
      setAmount("");
      setOffset(0);
      setPaymentsOffset(0);
      setReload((c) => c + 1);
    } catch (err) {
      const serviceError = err instanceof PurchaseServiceError ? err : null;
      const outstandingDetail =
        serviceError?.details && typeof serviceError.details.total_outstanding === "string"
          ? serviceError.details.total_outstanding
          : serviceError?.details && typeof serviceError.details.total_outstanding === "number"
            ? String(serviceError.details.total_outstanding)
            : null;
      setPayError(
        `${message(err, "Gagal mencatat pembayaran sekaligus.")}${
          outstandingDetail ? ` Total utang supplier saat ini ${formatRupiah(outstandingDetail)}.` : ""
        }`,
      );
      setConfirmOpen(false);
    } finally {
      setPaying(false);
    }
  };

  if (loading) {
    return (
      <section className="mx-auto max-w-5xl space-y-3" role="status" aria-label="Memuat detail utang supplier">
        <Skeleton className="h-10 w-64" />
        <Skeleton className="h-24 w-full" />
        <Skeleton className="h-48 w-full" />
      </section>
    );
  }

  if (error) {
    return (
      <section className="mx-auto max-w-5xl">
        <ErrorState description={error} onRetry={() => setReload((c) => c + 1)} />
      </section>
    );
  }

  return (
    <section className="mx-auto max-w-5xl space-y-5" aria-labelledby="payable-detail-title">
      <PurchaseTabs active="payables" />

      <Link
        to="/pembelian/utang"
        className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
      >
        <ArrowLeft aria-hidden="true" size={17} />
        Kembali ke ringkasan utang
      </Link>

      <div>
        <h1 id="payable-detail-title" className="text-2xl font-semibold text-on-surface">
          {supplierName ?? "Supplier"}
        </h1>
        <p className="mt-2 text-sm text-on-surface-variant">
          Total sisa utang:{" "}
          <span className="font-semibold tabular-nums text-on-surface">
            {formatRupiah(outstanding)}
          </span>
        </p>
      </div>

      {success ? (
        <Card className="space-y-3 p-4 sm:p-5">
          <h2 className="font-semibold text-on-surface">Pembayaran sekaligus tersimpan</h2>
          <ul className="space-y-1 text-sm tabular-nums">
            {success.allocations.map((alloc) => (
              <li key={alloc.paymentId}>
                <span className="font-mono">{alloc.docNumber}</span> dibayar{" "}
                {formatRupiah(alloc.amount)} · sisa {formatRupiah(alloc.remaining)} ·{" "}
                {alloc.paymentStatus === "PAID" ? "Lunas" : "Sebagian"}
              </li>
            ))}
          </ul>
          <p className="text-sm text-on-surface-variant">
            Sisa total utang supplier: {formatRupiah(success.remainingTotalAfter)}
          </p>
        </Card>
      ) : null}

      {isAdmin && outstandingNum > 0 ? (
        <Card className="space-y-4 p-4 sm:p-5">
          <h2 className="font-semibold text-on-surface">Bayar Sekaligus</h2>
          {payError ? (
            <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
              {payError}
            </p>
          ) : null}
          <div className="grid gap-3 sm:grid-cols-2">
            <TextField
              label="Jumlah bayar (Rp)"
              value={amount}
              inputMode="numeric"
              placeholder="0"
              onChange={(event) => setAmount(event.target.value)}
              helperText={`Total utang ${formatRupiah(outstanding)}`}
            />
            <SelectField
              label="Metode pembayaran"
              value={method}
              onChange={(event) => setMethod(event.target.value as PurchasePaymentMethod)}
            >
              <option value="CASH">Tunai</option>
              <option value="TRANSFER">Transfer</option>
            </SelectField>
          </div>
          <Button variant="tonal" onClick={() => setAmount(outstanding)}>
            Lunasi semua {formatRupiah(outstanding)}
          </Button>
          <TextareaField
            label="Catatan (opsional)"
            value={note}
            rows={2}
            onChange={(event) => setNote(event.target.value)}
          />
          {previewLines.length > 0 ? (
            <div className="space-y-1 rounded-sm bg-surface-container-low p-3 text-sm">
              <p className="font-semibold">Perkiraan alokasi (hasil resmi dari sistem):</p>
              <ul className="space-y-1 tabular-nums">
                {previewLines.map((line) => (
                  <li key={line.docNumber}>
                    <span className="font-mono">{line.docNumber}</span>{" "}
                    {line.outcome === "lunas"
                      ? `lunas ${formatRupiah(String(line.amount))}`
                      : line.outcome === "sebagian"
                        ? `sebagian ${formatRupiah(String(line.amount))}`
                        : "tidak tersentuh"}
                  </li>
                ))}
              </ul>
            </div>
          ) : null}
          <Button icon={<Wallet aria-hidden="true" size={18} />} disabled={paying} onClick={openConfirm}>
            Bayar Sekaligus
          </Button>
        </Card>
      ) : null}

      <div>
        <h2 className="mb-3 text-lg font-semibold text-on-surface">Pembelian Berutang (tertua dulu)</h2>
        {purchases.length === 0 ? (
          <Card>
            <EmptyState
              title="Tidak ada utang"
              description="Semua pembelian supplier ini sudah lunas."
            />
          </Card>
        ) : (
          <>
            <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
              <table className="w-full border-collapse text-left text-sm">
                <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                  <tr>
                    {["Nomor", "Tanggal", "Nomor nota", "Total", "Dibayar", "Sisa", "Status"].map((heading) => (
                      <th key={heading} scope="col" className="px-4 py-3 font-medium">
                        {heading}
                      </th>
                    ))}
                  </tr>
                </thead>
                <tbody className="divide-y divide-outline-variant">
                  {purchases.map((purchase) => (
                    <tr key={purchase.purchaseId} className="hover:bg-surface-container-low">
                      <td className="whitespace-nowrap px-4 py-3">
                        <Link
                          to={`/pembelian/${purchase.purchaseId}`}
                          className="font-mono text-xs font-semibold text-on-surface underline"
                        >
                          {purchase.docNumber}
                        </Link>
                      </td>
                      <td className="whitespace-nowrap px-4 py-3 tabular-nums">{formatDate(purchase.purchaseDate)}</td>
                      <td className="px-4 py-3 tabular-nums">{purchase.supplierInvoice ?? "-"}</td>
                      <td className="whitespace-nowrap px-4 py-3 tabular-nums">{formatRupiah(purchase.total)}</td>
                      <td className="whitespace-nowrap px-4 py-3 tabular-nums">{formatRupiah(purchase.paidTotal)}</td>
                      <td className="whitespace-nowrap px-4 py-3 font-semibold tabular-nums">{formatRupiah(purchase.remaining)}</td>
                      <td className="px-4 py-3">{paymentStatusBadge(purchase.paymentStatus)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>

            <div className="space-y-3 lg:hidden">
              {purchases.map((purchase) => (
                <Card key={purchase.purchaseId} className="space-y-2 p-4 text-sm">
                  <div className="flex items-start justify-between gap-3">
                    <Link
                      to={`/pembelian/${purchase.purchaseId}`}
                      className="font-mono text-xs font-semibold text-on-surface underline"
                    >
                      {purchase.docNumber}
                    </Link>
                    {paymentStatusBadge(purchase.paymentStatus)}
                  </div>
                  <p className="text-on-surface-variant tabular-nums">
                    {formatDate(purchase.purchaseDate)}
                    {purchase.supplierInvoice ? ` · Nota ${purchase.supplierInvoice}` : ""}
                  </p>
                  <p className="tabular-nums">
                    Total {formatRupiah(purchase.total)} · Dibayar {formatRupiah(purchase.paidTotal)} · Sisa{" "}
                    <span className="font-semibold">{formatRupiah(purchase.remaining)}</span>
                  </p>
                </Card>
              ))}
            </div>

            <div className="mt-4 flex items-center justify-between gap-3">
              <p className="text-sm text-on-surface-variant">
                Menampilkan {total === 0 ? 0 : offset + 1}–{offset + purchases.length} dari {total} pembelian berutang
              </p>
              <div className="flex gap-2">
                <Button
                  variant="outlined"
                  disabled={offset === 0}
                  onClick={() => setOffset((c) => Math.max(0, c - PAGE_SIZE))}
                >
                  Sebelumnya
                </Button>
                <Button
                  variant="outlined"
                  disabled={offset + purchases.length >= total}
                  onClick={() => setOffset((c) => c + PAGE_SIZE)}
                >
                  Selanjutnya
                </Button>
              </div>
            </div>
          </>
        )}
      </div>

      <div>
        <h2 className="mb-3 text-lg font-semibold text-on-surface">Riwayat Pembayaran</h2>
        {paymentsLoading ? (
          <div className="space-y-3" role="status" aria-label="Memuat riwayat pembayaran">
            <Skeleton className="h-16 w-full" />
            <Skeleton className="h-16 w-full" />
          </div>
        ) : paymentsError ? (
          <ErrorState description={paymentsError} onRetry={() => setReload((c) => c + 1)} />
        ) : payments.length === 0 ? (
          <Card>
            <EmptyState title="Belum ada pembayaran" description="Riwayat pembayaran supplier ini akan muncul di sini." />
          </Card>
        ) : (
          <>
            <ul className="space-y-2">
              {payments.map((payment) => (
                <li key={payment.paymentId}>
                  <Card className="flex flex-wrap items-center justify-between gap-2 p-4 text-sm">
                    <div>
                      <span className="tabular-nums">{formatDateTimeWIB(payment.paidAt)}</span>{" "}
                      <span className="font-mono text-xs">{payment.docNumber}</span>{" "}
                      {payment.paymentGroupId ? (
                        <span className="ml-1">
                          <StatusBadge kind="neutral">Bayar sekaligus</StatusBadge>
                        </span>
                      ) : null}
                      <span className="block text-xs text-on-surface-variant">
                        {payment.method === "CASH" ? "Tunai" : "Transfer"} · {payment.createdByName ?? "-"}
                        {payment.note ? ` · ${payment.note}` : ""}
                      </span>
                    </div>
                    <span className="font-semibold tabular-nums">{formatRupiah(payment.amount)}</span>
                  </Card>
                </li>
              ))}
            </ul>
            <div className="mt-4 flex items-center justify-between gap-3">
              <p className="text-sm text-on-surface-variant">
                Menampilkan {paymentsTotal === 0 ? 0 : paymentsOffset + 1}–
                {paymentsOffset + payments.length} dari {paymentsTotal} pembayaran
              </p>
              <div className="flex gap-2">
                <Button
                  variant="outlined"
                  disabled={paymentsOffset === 0}
                  onClick={() => setPaymentsOffset((c) => Math.max(0, c - PAGE_SIZE))}
                >
                  Sebelumnya
                </Button>
                <Button
                  variant="outlined"
                  disabled={paymentsOffset + payments.length >= paymentsTotal}
                  onClick={() => setPaymentsOffset((c) => c + PAGE_SIZE)}
                >
                  Selanjutnya
                </Button>
              </div>
            </div>
          </>
        )}
      </div>

      <Modal
        open={confirmOpen}
        onClose={() => {
          if (!paying) setConfirmOpen(false);
        }}
        title="Bayar sekaligus?"
        description={supplierName ?? undefined}
        variant="warning"
      >
        <div className="space-y-4">
          <p className="text-sm text-on-surface-variant">
            Jumlah {formatRupiah(String(amountParsed ?? 0))} via{" "}
            {method === "CASH" ? "Tunai" : "Transfer"} akan dialokasikan ke {touchedCount}{" "}
            pembelian berutang tertua. Pembayaran tidak dapat diedit atau dihapus.
          </p>
          <div className="flex justify-end gap-3">
            <Button variant="outlined" disabled={paying} onClick={() => setConfirmOpen(false)}>
              Kembali periksa
            </Button>
            <Button disabled={paying} onClick={() => void submitAllocate()}>
              {paying ? "Menyimpan..." : "Ya, bayar sekaligus"}
            </Button>
          </div>
        </div>
      </Modal>
    </section>
  );
}
