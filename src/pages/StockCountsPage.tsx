import { useEffect, useState } from "react";
import { Link, useNavigate } from "react-router-dom";
import { ClipboardList, Eye, Play } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Modal } from "../components/ui/Modal";
import { SelectField, TextareaField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import { usePayloadIdempotencyKey } from "../utils/idempotency";
import {
  listStockCounts,
  startStockCount,
  StockServiceError,
  type StockCountListItem,
  type StockCountListStatus,
  type StockCountLocation,
} from "../services/stockService";
import { formatDateTimeWIB } from "../utils/formatters";

const PAGE_SIZE = 50;

function message(error: unknown, fallback: string): string {
  return error instanceof StockServiceError ? error.message : fallback;
}

export function countStatusBadge(status: string) {
  if (status === "IN_PROGRESS") return <StatusBadge kind="warning">Berjalan</StatusBadge>;
  if (status === "APPROVED") return <StatusBadge kind="success">Disetujui</StatusBadge>;
  if (status === "CANCELLED") return <StatusBadge kind="error">Dibatalkan</StatusBadge>;
  return <StatusBadge kind="neutral">{status}</StatusBadge>;
}

function CountCard({ item }: { item: StockCountListItem }) {
  return (
    <Card className="space-y-3 p-4">
      <div className="flex items-start justify-between gap-3">
        <div>
          <h2 className="font-mono text-sm font-semibold text-on-surface">{item.docNumber}</h2>
          <p className="mt-1 text-xs text-on-surface-variant tabular-nums">
            {formatDateTimeWIB(item.startedAt)}
          </p>
        </div>
        {countStatusBadge(item.status)}
      </div>
      <dl className="grid grid-cols-2 gap-3 border-t border-outline-variant pt-3 text-sm">
        <div>
          <dt className="text-xs text-on-surface-variant">Lokasi</dt>
          <dd className="mt-1">{item.locationName}</dd>
        </div>
        <div>
          <dt className="text-xs text-on-surface-variant">Pelaksana</dt>
          <dd className="mt-1">{item.startedByName ?? "-"}</dd>
        </div>
        <div>
          <dt className="text-xs text-on-surface-variant">Jumlah item</dt>
          <dd className="mt-1 tabular-nums">{item.itemCount}</dd>
        </div>
        <div>
          <dt className="text-xs text-on-surface-variant">Berselisih</dt>
          <dd className="mt-1 tabular-nums">{item.differenceCount}</dd>
        </div>
      </dl>
      <Link
        to={`/stok/opname/${item.countId}`}
        className="inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-4 font-semibold text-on-surface hover:bg-surface-container-low"
      >
        <Eye aria-hidden="true" size={17} />
        Detail
      </Link>
    </Card>
  );
}

export function StockCountsPage() {
  const { user } = useAuth();
  const isAdmin = user?.role === "ADMIN";
  const navigate = useNavigate();

  const [items, setItems] = useState<StockCountListItem[]>([]);
  const [total, setTotal] = useState(0);
  const [counts, setCounts] = useState({ all: 0, inProgress: 0, approved: 0, cancelled: 0 });
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [locationFilter, setLocationFilter] = useState<string>("ALL");
  const [statusFilter, setStatusFilter] = useState<StockCountListStatus>("ALL");
  const [offset, setOffset] = useState(0);
  const [reload, setReload] = useState(0);

  const [startOpen, setStartOpen] = useState(false);
  const [startLocation, setStartLocation] = useState<StockCountLocation>("WAREHOUSE");
  const [startNote, setStartNote] = useState("");
  const [startError, setStartError] = useState<string | null>(null);
  const [runningLink, setRunningLink] = useState<string | null>(null);
  const [starting, setStarting] = useState(false);
  const startKey = usePayloadIdempotencyKey();

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void listStockCounts({
      location: locationFilter === "ALL" ? null : (locationFilter as StockCountLocation),
      status: statusFilter,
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
      .catch((err: unknown) => {
        if (active) setError(message(err, "Gagal memuat daftar opname."));
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [locationFilter, offset, reload, statusFilter]);

  const submitStart = async () => {
    setStartError(null);
    setRunningLink(null);
    if (startNote.trim().length > 500) {
      setStartError("Catatan maksimal 500 karakter.");
      return;
    }
    setStarting(true);
    try {
      const payload = {
        location: startLocation,
        note: startNote.trim() || null,
      };
      const result = await startStockCount({
        ...payload,
        idempotencyKey: startKey.get(payload),
      });
      startKey.reset();
      setStartOpen(false);
      setStartNote("");
      void navigate(`/stok/opname/${result.countId}`);
    } catch (err) {
      const text = message(err, "Gagal memulai opname.");
      setStartError(text);
      if (/berjalan/i.test(text)) {
        try {
          const running = await listStockCounts({
            location: startLocation,
            status: "IN_PROGRESS",
            limit: 1,
            offset: 0,
          });
          const found = running.items[0];
          if (found) setRunningLink(found.countId);
        } catch {
          setRunningLink(null);
        }
      }
      setReload((c) => c + 1);
    } finally {
      setStarting(false);
    }
  };

  const hasPrevious = offset > 0;
  const canGoNext = offset + items.length < total;

  return (
    <section className="mx-auto max-w-6xl space-y-5" aria-labelledby="counts-title">
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 id="counts-title" className="text-2xl font-semibold text-on-surface">
            Stok Opname
          </h1>
          <p className="mt-2 text-sm text-on-surface-variant">
            Hitung fisik per batch lalu setujui penyesuaiannya.
          </p>
        </div>
        {isAdmin ? (
          <Button icon={<Play aria-hidden="true" size={18} />} onClick={() => setStartOpen(true)}>
            Mulai Opname
          </Button>
        ) : null}
      </div>

      <div className="flex flex-wrap gap-2" aria-label="Jumlah opname per status">
        <StatusBadge kind="neutral">Semua ({counts.all})</StatusBadge>
        <StatusBadge kind="warning">Berjalan ({counts.inProgress})</StatusBadge>
        <StatusBadge kind="success">Disetujui ({counts.approved})</StatusBadge>
        <StatusBadge kind="error">Dibatalkan ({counts.cancelled})</StatusBadge>
      </div>

      <Card className="grid gap-3 p-4 sm:grid-cols-2 sm:p-5">
        <SelectField
          label="Filter lokasi"
          value={locationFilter}
          onChange={(event) => {
            setLocationFilter(event.target.value);
            setOffset(0);
          }}
        >
          <option value="ALL">Semua lokasi</option>
          <option value="WAREHOUSE">Gudang</option>
          <option value="STORE">Toko</option>
        </SelectField>
        <SelectField
          label="Filter status"
          value={statusFilter}
          onChange={(event) => {
            setStatusFilter(event.target.value as StockCountListStatus);
            setOffset(0);
          }}
        >
          <option value="ALL">Semua status</option>
          <option value="IN_PROGRESS">Berjalan</option>
          <option value="APPROVED">Disetujui</option>
          <option value="CANCELLED">Dibatalkan</option>
        </SelectField>
      </Card>

      {loading ? (
        <div className="space-y-3" role="status" aria-label="Memuat daftar opname">
          <Skeleton className="h-16 w-full" />
          <Skeleton className="h-24 w-full" />
          <Skeleton className="h-24 w-full" />
        </div>
      ) : error ? (
        <ErrorState description={error} onRetry={() => setReload((c) => c + 1)} />
      ) : items.length === 0 ? (
        <Card>
          <EmptyState
            title="Belum ada opname"
            description="Opname yang dimulai akan muncul di sini."
            action={
              isAdmin ? (
                <Button onClick={() => setStartOpen(true)}>Mulai Opname</Button>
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
                  {["Nomor", "Lokasi", "Status", "Tanggal", "Pelaksana", "Item", "Berselisih", "Aksi"].map(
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
                  <tr key={item.countId} className="hover:bg-surface-container-low">
                    <td className="whitespace-nowrap px-4 py-3 font-mono text-xs">{item.docNumber}</td>
                    <td className="px-4 py-3">{item.locationName}</td>
                    <td className="px-4 py-3">{countStatusBadge(item.status)}</td>
                    <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                      {formatDateTimeWIB(item.startedAt)}
                    </td>
                    <td className="px-4 py-3">{item.startedByName ?? "-"}</td>
                    <td className="px-4 py-3 tabular-nums">{item.itemCount}</td>
                    <td className="px-4 py-3 tabular-nums">{item.differenceCount}</td>
                    <td className="px-4 py-2">
                      <Link
                        to={`/stok/opname/${item.countId}`}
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
              <CountCard key={item.countId} item={item} />
            ))}
          </div>

          <div className="flex items-center justify-between gap-3">
            <p className="text-sm text-on-surface-variant">
              Menampilkan {total === 0 ? 0 : offset + 1}–{offset + items.length} dari {total} opname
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

      <Modal
        open={startOpen}
        onClose={() => {
          if (!starting) setStartOpen(false);
        }}
        title="Mulai stok opname"
        description="Snapshot saldo sistem diambil saat opname dimulai."
      >
        {startError ? (
          <div role="alert" className="mb-4 space-y-2 rounded-sm bg-error-container p-3 text-sm text-on-error-container">
            <p>{startError}</p>
            {runningLink ? (
              <p>
                <Link to={`/stok/opname/${runningLink}`} className="font-semibold underline">
                  Lihat opname yang sedang berjalan
                </Link>
              </p>
            ) : null}
          </div>
        ) : null}
        <div className="space-y-4">
          <SelectField
            label="Lokasi opname"
            value={startLocation}
            onChange={(event) => setStartLocation(event.target.value as StockCountLocation)}
          >
            <option value="WAREHOUSE">Gudang</option>
            <option value="STORE">Toko</option>
          </SelectField>
          <TextareaField
            label="Catatan (opsional)"
            value={startNote}
            rows={2}
            onChange={(event) => setStartNote(event.target.value)}
            placeholder="Contoh: opname mingguan"
          />
          <div className="flex justify-end gap-3">
            <Button variant="outlined" disabled={starting} onClick={() => setStartOpen(false)}>
              Batal
            </Button>
            <Button disabled={starting} icon={<ClipboardList aria-hidden="true" size={17} />} onClick={() => void submitStart()}>
              {starting ? "Memulai..." : "Mulai opname"}
            </Button>
          </div>
        </div>
      </Modal>
    </section>
  );
}
