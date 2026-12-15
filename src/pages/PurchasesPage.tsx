import { useEffect, useState } from "react";
import { Link } from "react-router-dom";
import { Eye, PackagePlus } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { Chip } from "../components/ui/Chip";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { SearchBar } from "../components/ui/SearchBar";
import { SelectField } from "../components/ui/FormFields";
import { DateField } from "../components/ui/DateField";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  listPurchases,
  PurchaseServiceError,
  type PurchaseListItem,
  type PurchasePaymentStatusFilter,
} from "../services/purchaseService";
import {
  listSuppliers,
  SupplierServiceError,
  type Supplier,
} from "../services/supplierService";
import { formatRupiah } from "../utils/formatters";
import { PurchaseTabs } from "./PurchaseTabs";

const PAGE_SIZE = 50;

function message(error: unknown, fallback: string): string {
  if (error instanceof PurchaseServiceError || error instanceof SupplierServiceError) {
    return error.message;
  }
  return fallback;
}

function formatDate(value: string): string {
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(value);
  return match ? `${match[3]}-${match[2]}-${match[1]}` : value;
}

export function paymentStatusBadge(status: string) {
  if (status === "UNPAID") return <StatusBadge kind="error">Belum Bayar</StatusBadge>;
  if (status === "PARTIAL") return <StatusBadge kind="warning">Sebagian</StatusBadge>;
  if (status === "PAID") return <StatusBadge kind="success">Lunas</StatusBadge>;
  return <StatusBadge kind="neutral">{status}</StatusBadge>;
}

function PurchaseCard({ item }: { item: PurchaseListItem }) {
  return (
    <Card className="space-y-3 p-4">
      <div className="flex items-start justify-between gap-3">
        <div>
          <h2 className="font-mono text-sm font-semibold text-on-surface">{item.docNumber}</h2>
          <p className="mt-1 text-xs text-on-surface-variant tabular-nums">
            {formatDate(item.purchaseDate)}
          </p>
        </div>
        {paymentStatusBadge(item.paymentStatus)}
      </div>
      <div className="flex flex-wrap items-center gap-2 text-sm">
        <span className="font-medium">{item.supplierName ?? "-"}</span>
        {item.supplierIsTemporary ? <StatusBadge kind="neutral">Sementara</StatusBadge> : null}
      </div>
      <dl className="grid grid-cols-3 gap-3 border-t border-outline-variant pt-3 text-sm">
        <div>
          <dt className="text-xs text-on-surface-variant">Total</dt>
          <dd className="mt-1 font-semibold tabular-nums">{formatRupiah(item.total)}</dd>
        </div>
        <div>
          <dt className="text-xs text-on-surface-variant">Dibayar</dt>
          <dd className="mt-1 tabular-nums">{formatRupiah(item.paidTotal)}</dd>
        </div>
        <div>
          <dt className="text-xs text-on-surface-variant">Sisa</dt>
          <dd className="mt-1 tabular-nums">{formatRupiah(item.remaining)}</dd>
        </div>
      </dl>
      <p className="text-xs text-on-surface-variant">{item.locationName}</p>
      <Link
        to={`/pembelian/${item.purchaseId}`}
        className="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
      >
        <Eye aria-hidden="true" size={17} />
        Detail
      </Link>
    </Card>
  );
}

export function PurchasesPage() {
  const { user } = useAuth();
  const isAdmin = user?.role === "ADMIN";
  const isOwner = user?.role === "OWNER";

  const [suppliers, setSuppliers] = useState<Supplier[]>([]);
  const [supplierError, setSupplierError] = useState<string | null>(null);

  const [items, setItems] = useState<PurchaseListItem[]>([]);
  const [total, setTotal] = useState(0);
  const [counts, setCounts] = useState({ all: 0, unpaid: 0, partial: 0, paid: 0 });
  const [loading, setLoading] = useState(true);
  const [listError, setListError] = useState<string | null>(null);
  const [search, setSearch] = useState("");
  const [debouncedSearch, setDebouncedSearch] = useState("");
  const [status, setStatus] = useState<PurchasePaymentStatusFilter>("ALL");
  const [supplierId, setSupplierId] = useState<string>("ALL");
  const [dateFrom, setDateFrom] = useState("");
  const [dateTo, setDateTo] = useState("");
  const [offset, setOffset] = useState(0);
  const [reload, setReload] = useState(0);

  useEffect(() => {
    const timer = window.setTimeout(() => setDebouncedSearch(search.trim()), 300);
    return () => window.clearTimeout(timer);
  }, [search]);

  useEffect(() => {
    let active = true;
    void listSuppliers({ search: "", status: "ACTIVE", limit: 200, offset: 0 })
      .then((page) => {
        if (active) setSuppliers(page.items);
      })
      .catch((error: unknown) => {
        if (active) setSupplierError(message(error, "Gagal memuat daftar supplier."));
      });
    return () => {
      active = false;
    };
  }, [reload]);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setListError(null);
    void listPurchases({
      search: debouncedSearch,
      supplierId: supplierId === "ALL" ? null : supplierId,
      paymentStatus: status,
      dateFrom: dateFrom || null,
      dateTo: dateTo || null,
      limit: PAGE_SIZE,
      offset,
    })
      .then((result) => {
        if (active) {
          setItems(result.items);
          setTotal(result.total);
          setCounts(result.counts);
        }
      })
      .catch((error: unknown) => {
        if (active) setListError(message(error, "Gagal memuat daftar pembelian."));
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [dateFrom, dateTo, debouncedSearch, offset, reload, status, supplierId]);

  const hasPrevious = offset > 0;
  const canGoNext = offset + items.length < total;
  const hasFilter =
    debouncedSearch !== "" || status !== "ALL" || supplierId !== "ALL" || dateFrom !== "" || dateTo !== "";

  const statusChips: { key: PurchasePaymentStatusFilter; label: string; count: number }[] = [
    { key: "ALL", label: "Semua", count: counts.all },
    { key: "UNPAID", label: "Belum Bayar", count: counts.unpaid },
    { key: "PARTIAL", label: "Sebagian", count: counts.partial },
    { key: "PAID", label: "Lunas", count: counts.paid },
  ];

  return (
    <section className="mx-auto max-w-6xl space-y-5" aria-labelledby="purchases-title">
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div>
          <div className="flex flex-wrap items-center gap-3">
            <h1 id="purchases-title" className="text-2xl font-semibold text-on-surface">
              Pembelian
            </h1>
            {isOwner ? <StatusBadge kind="neutral">Hanya baca</StatusBadge> : null}
          </div>
          <p className="mt-2 text-sm text-on-surface-variant">
            Pembelian dari supplier diterima langsung sebagai stok baru.
          </p>
        </div>
        {isAdmin ? (
          <Link
            to="/pembelian/baru"
            className="inline-flex min-h-11 items-center gap-2 rounded-sm bg-primary px-4 font-semibold text-on-primary hover:bg-primary/90"
          >
            <PackagePlus aria-hidden="true" size={18} />
            Catat Pembelian
          </Link>
        ) : null}
      </div>

      <PurchaseTabs active="list" />

      <Card className="space-y-4 p-4 sm:p-5">
        <SearchBar
          value={search}
          onChange={(value) => {
            setSearch(value);
            setOffset(0);
          }}
          label="Cari pembelian berdasarkan nomor, nama supplier, atau nomor nota"
          placeholder="Cari nomor PUR, supplier, atau nomor nota"
        />
        <div className="flex flex-wrap gap-2" aria-label="Filter status pembayaran">
          {statusChips.map((chip) => (
            <Chip
              key={chip.key}
              selected={status === chip.key}
              onClick={() => {
                setStatus(chip.key);
                setOffset(0);
              }}
            >
              {chip.label} ({chip.count})
            </Chip>
          ))}
        </div>
        <div className="grid gap-3 sm:grid-cols-3">
          <SelectField
            label="Supplier"
            value={supplierId}
            onChange={(event) => {
              setSupplierId(event.target.value);
              setOffset(0);
            }}
            helperText={supplierError ?? undefined}
          >
            <option value="ALL">Semua supplier</option>
            {suppliers.map((supplier) => (
              <option key={supplier.id} value={supplier.id}>
                {supplier.name}
              </option>
            ))}
          </SelectField>
          <DateField
            label="Dari tanggal"
            value={dateFrom}
            onChange={(iso) => {
              setDateFrom(iso);
              setOffset(0);
            }}
          />
          <DateField
            label="Sampai tanggal"
            value={dateTo}
            error={
              dateFrom && dateTo && dateFrom > dateTo
                ? "Tanggal selesai tidak boleh sebelum tanggal mulai."
                : undefined
            }
            onChange={(iso) => {
              setDateTo(iso);
              setOffset(0);
            }}
          />
        </div>
      </Card>

      {loading ? (
        <div className="space-y-3" role="status" aria-label="Memuat daftar pembelian">
          <Skeleton className="h-14 w-full" />
          <Skeleton className="h-20 w-full" />
          <Skeleton className="h-20 w-full" />
          <Skeleton className="h-20 w-full" />
        </div>
      ) : listError ? (
        <ErrorState description={listError} onRetry={() => setReload((c) => c + 1)} />
      ) : items.length === 0 ? (
        <Card>
          <EmptyState
            title={hasFilter ? "Pembelian tidak ditemukan" : "Belum ada pembelian"}
            description={
              hasFilter
                ? "Coba ubah kata pencarian atau filter."
                : isAdmin
                  ? "Belum ada pembelian. Catat pembelian pertama Anda."
                  : "Belum ada pembelian."
            }
            action={
              isAdmin && !hasFilter ? (
                <Link
                  to="/pembelian/baru"
                  className="inline-flex min-h-11 items-center gap-2 rounded-sm bg-primary px-4 font-semibold text-on-primary hover:bg-primary/90"
                >
                  <PackagePlus aria-hidden="true" size={18} />
                  Catat Pembelian
                </Link>
              ) : null
            }
          />
        </Card>
      ) : (
        <>
          <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
            <table className="w-full border-collapse text-left text-sm">
              <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                <tr>
                  {["Nomor", "Tanggal", "Supplier", "Total", "Dibayar", "Sisa", "Status", "Lokasi", "Aksi"].map(
                    (heading) => (
                      <th key={heading} scope="col" className="px-4 py-3 font-medium">
                        {heading}
                      </th>
                    ),
                  )}
                </tr>
              </thead>
              <tbody className="divide-y divide-outline-variant">
                {items.map((item) => (
                  <tr key={item.purchaseId} className="hover:bg-surface-container-low">
                    <td className="whitespace-nowrap px-4 py-3 font-mono text-xs">{item.docNumber}</td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">{formatDate(item.purchaseDate)}</td>
                    <td className="px-4 py-3">
                      <div className="flex flex-wrap items-center gap-2">
                        <span>{item.supplierName ?? "-"}</span>
                        {item.supplierIsTemporary ? (
                          <StatusBadge kind="neutral">Sementara</StatusBadge>
                        ) : null}
                      </div>
                    </td>
                    <td className="whitespace-nowrap px-4 py-3 font-semibold tabular-nums">{formatRupiah(item.total)}</td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">{formatRupiah(item.paidTotal)}</td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">{formatRupiah(item.remaining)}</td>
                    <td className="px-4 py-3">{paymentStatusBadge(item.paymentStatus)}</td>
                    <td className="px-4 py-3">{item.locationName}</td>
                    <td className="px-4 py-2">
                      <Link
                        to={`/pembelian/${item.purchaseId}`}
                        className="inline-flex min-h-11 items-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-3 text-sm font-semibold text-on-surface hover:bg-surface-container-low"
                      >
                        <Eye aria-hidden="true" size={17} />
                        Detail
                      </Link>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <div className="space-y-3 lg:hidden">
            {items.map((item) => (
              <PurchaseCard key={item.purchaseId} item={item} />
            ))}
          </div>

          <div className="flex items-center justify-between gap-3">
            <p className="text-sm text-on-surface-variant">
              Menampilkan {total === 0 ? 0 : offset + 1}–{offset + items.length} dari {total} pembelian
            </p>
            <div className="flex gap-2">
              <Button
                variant="outlined"
                disabled={!hasPrevious || loading}
                onClick={() => setOffset((current) => Math.max(0, current - PAGE_SIZE))}
              >
                Sebelumnya
              </Button>
              <Button
                variant="outlined"
                disabled={!canGoNext || loading}
                onClick={() => setOffset((current) => current + PAGE_SIZE)}
              >
                Selanjutnya
              </Button>
            </div>
          </div>
        </>
      )}
    </section>
  );
}
