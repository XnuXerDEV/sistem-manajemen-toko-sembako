import { useEffect, useMemo, useState } from "react";
import { Link, useParams } from "react-router-dom";
import { ArrowLeft, Pencil } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Modal } from "../components/ui/Modal";
import { SelectField, TextareaField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  getProduct,
  ProductServiceError,
  type Product,
} from "../services/productService";
import {
  listStockBatches,
  listStockCard,
  listStockSummary,
  setStockBatchStatus,
  StockServiceError,
  type StockBatchItem,
  type StockBatchListFilter,
  type StockBatchStatus,
  type StockCardItem,
  type StockLocationFilter,
  type StockSummaryItem,
} from "../services/stockService";
import { formatQuantity, formatRupiah } from "../utils/formatters";

const PAGE_SIZE = 50;
const BATCH_STATUSES: StockBatchStatus[] = [
  "AVAILABLE",
  "QUARANTINE",
  "DAMAGED",
  "EXPIRED",
];

const BATCH_STATUS_LABEL: Record<string, string> = {
  AVAILABLE: "Tersedia",
  QUARANTINE: "Karantina",
  DAMAGED: "Rusak",
  EXPIRED: "Kedaluwarsa",
};

const MOVEMENT_LABEL: Record<string, string> = {
  OPENING: "Stok awal",
  PURCHASE: "Pembelian",
  SALE: "Penjualan",
  RETURN_IN: "Retur masuk",
  RETURN_OUT: "Retur keluar",
  TRANSFER_IN: "Pindah masuk",
  TRANSFER_OUT: "Pindah keluar",
  ADJUSTMENT_IN: "Penyesuaian masuk",
  ADJUSTMENT_OUT: "Penyesuaian keluar",
  DAMAGE: "Rusak",
};

const REFERENCE_LABEL: Record<string, string> = {
  STOCK_TRANSFER: "Pemindahan",
  STOCK_COUNT: "Opname",
  stock_opening_record: "Stok awal",
  stock_transfer_create: "Pemindahan",
};

function message(error: unknown, fallback: string): string {
  if (error instanceof StockServiceError || error instanceof ProductServiceError) {
    return error.message;
  }
  return fallback;
}

/** "2027-01-05" -> "05-01-2027"; null -> "-". */
function formatExpiryDate(value: string | null): string {
  if (!value) return "-";
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(value);
  if (!match) return value;
  return `${match[3]}-${match[2]}-${match[1]}`;
}

function expiryRemaining(value: string | null): {
  text: string;
  kind: "error" | "warning" | "neutral";
} | null {
  if (!value) return null;
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(value);
  if (!match) return null;
  const expiry = Date.UTC(Number(match[1]), Number(match[2]) - 1, Number(match[3]));
  const now = new Date();
  const today = Date.UTC(now.getFullYear(), now.getMonth(), now.getDate());
  const days = Math.round((expiry - today) / 86_400_000);
  if (days < 0) return { text: "Sudah kedaluwarsa", kind: "error" };
  if (days === 0) return { text: "Kedaluwarsa hari ini", kind: "warning" };
  return {
    text: `${days} hari lagi`,
    kind: days <= 14 ? "warning" : "neutral",
  };
}

function batchStatusBadge(status: string) {
  if (status === "AVAILABLE") return <StatusBadge kind="success">Tersedia</StatusBadge>;
  if (status === "QUARANTINE") return <StatusBadge kind="warning">Karantina</StatusBadge>;
  if (status === "DAMAGED") return <StatusBadge kind="error">Rusak</StatusBadge>;
  return <StatusBadge kind="error">Kedaluwarsa</StatusBadge>;
}

function signedQuantity(value: string, unit?: string): string {
  const formatted = formatQuantity(value, unit);
  return value.startsWith("-") || value === "0" ? formatted : `+${formatted}`;
}

export function StockDetailPage() {
  const { productId = "" } = useParams();
  const { user } = useAuth();
  const isAdmin = user?.role === "ADMIN";

  const [product, setProduct] = useState<Product | null>(null);
  const [summary, setSummary] = useState<StockSummaryItem | null>(null);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [reloadHeader, setReloadHeader] = useState(0);

  const [tab, setTab] = useState<"batch" | "card">("batch");

  const [batches, setBatches] = useState<StockBatchItem[]>([]);
  const [batchTotal, setBatchTotal] = useState(0);
  const [batchLoading, setBatchLoading] = useState(true);
  const [batchError, setBatchError] = useState<string | null>(null);
  const [batchLocation, setBatchLocation] = useState<StockLocationFilter>("ALL");
  const [batchStatus, setBatchStatus] = useState<StockBatchListFilter>("ALL");
  const [batchPage, setBatchPage] = useState<{ key: string; offset: number }>({
    key: "",
    offset: 0,
  });
  const [reloadBatches, setReloadBatches] = useState(0);

  const [cards, setCards] = useState<StockCardItem[]>([]);
  const [cardTotal, setCardTotal] = useState(0);
  const [cardLoading, setCardLoading] = useState(true);
  const [cardError, setCardError] = useState<string | null>(null);
  const [cardLocation, setCardLocation] = useState<StockLocationFilter>("ALL");
  const [cardPage, setCardPage] = useState<{ key: string; offset: number }>({
    key: "",
    offset: 0,
  });
  const [reloadCards, setReloadCards] = useState(0);

  const [editingBatch, setEditingBatch] = useState<StockBatchItem | null>(null);
  const [newStatus, setNewStatus] = useState<StockBatchStatus>("AVAILABLE");
  const [reason, setReason] = useState("");
  const [reasonError, setReasonError] = useState<string | null>(null);
  const [statusError, setStatusError] = useState<string | null>(null);
  const [savingStatus, setSavingStatus] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setLoadError(null);
    void (async () => {
      const prod = await getProduct(productId);
      let sum: StockSummaryItem | null = null;
      try {
        const page = await listStockSummary({ search: prod.sku, limit: 50, offset: 0 });
        sum = page.items.find((item) => item.productId === prod.id) ?? null;
      } catch {
        sum = null;
      }
      if (active) {
        setProduct(prod);
        setSummary(sum);
      }
    })()
      .catch((error: unknown) => {
        if (active) setLoadError(message(error, "Gagal memuat detail stok."));
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [productId, reloadHeader]);

  const batchFilterKey = JSON.stringify([productId, batchLocation, batchStatus]);
  const batchOffset = batchPage.key === batchFilterKey ? batchPage.offset : 0;

  useEffect(() => {
    let active = true;
    setBatchLoading(true);
    setBatchError(null);
    void listStockBatches({
      productId,
      location: batchLocation,
      status: batchStatus,
      limit: PAGE_SIZE,
      offset: batchOffset,
    })
      .then((result) => {
        if (active) {
          setBatches(result.items);
          setBatchTotal(result.total);
        }
      })
      .catch((error: unknown) => {
        if (active) setBatchError(message(error, "Gagal memuat daftar batch."));
      })
      .finally(() => {
        if (active) setBatchLoading(false);
      });
    return () => {
      active = false;
    };
  }, [batchLocation, batchOffset, batchStatus, productId, reloadBatches]);

  const cardFilterKey = JSON.stringify([productId, cardLocation]);
  const cardOffset = cardPage.key === cardFilterKey ? cardPage.offset : 0;

  useEffect(() => {
    let active = true;
    setCardLoading(true);
    setCardError(null);
    void listStockCard({
      productId,
      location: cardLocation,
      limit: PAGE_SIZE,
      offset: cardOffset,
    })
      .then((result) => {
        if (active) {
          setCards(result.items);
          setCardTotal(result.total);
        }
      })
      .catch((error: unknown) => {
        if (active) setCardError(message(error, "Gagal memuat kartu stok."));
      })
      .finally(() => {
        if (active) setCardLoading(false);
      });
    return () => {
      active = false;
    };
  }, [cardLocation, cardOffset, productId, reloadCards]);

  const totals = useMemo(() => {
    if (summary) {
      return {
        warehouse: summary.warehouseQty,
        store: summary.storeQty,
        total: summary.totalQty,
        unitCode: summary.baseUnitCode,
        value: summary.inventoryValue,
      };
    }
    return null;
  }, [summary]);

  const openStatusModal = (batch: StockBatchItem) => {
    setEditingBatch(batch);
    setNewStatus(
      BATCH_STATUSES.includes(batch.status as StockBatchStatus)
        ? (batch.status as StockBatchStatus)
        : "AVAILABLE",
    );
    setReason("");
    setReasonError(null);
    setStatusError(null);
  };

  const submitStatus = async () => {
    if (!editingBatch) return;
    if (reason.trim().length < 3) {
      setReasonError("Alasan wajib diisi minimal 3 karakter.");
      return;
    }
    setSavingStatus(true);
    setStatusError(null);
    setReasonError(null);
    try {
      await setStockBatchStatus({
        batchId: editingBatch.batchId,
        status: newStatus,
        reason: reason.trim(),
      });
      setEditingBatch(null);
      setNotice(`Status batch ${editingBatch.batchCode} diubah.`);
      setReloadBatches((current) => current + 1);
      setReloadCards((current) => current + 1);
      setReloadHeader((current) => current + 1);
    } catch (error) {
      setStatusError(message(error, "Gagal mengubah status batch."));
    } finally {
      setSavingStatus(false);
    }
  };

  if (loading) {
    return (
      <section className="mx-auto max-w-6xl space-y-3" role="status" aria-label="Memuat detail stok">
        <Skeleton className="h-10 w-56" />
        <Skeleton className="h-32 w-full" />
        <Skeleton className="h-40 w-full" />
      </section>
    );
  }

  if (loadError || !product) {
    return (
      <section className="mx-auto max-w-6xl space-y-5">
        <ErrorState
          description={loadError ?? "Produk tidak ditemukan."}
          onRetry={() => setReloadHeader((current) => current + 1)}
        />
      </section>
    );
  }

  const unitCode = totals?.unitCode ?? summary?.baseUnitCode ?? "";

  return (
    <section className="mx-auto max-w-6xl space-y-5" aria-labelledby="stock-detail-title">
      <Link
        to="/stok"
        className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
      >
        <ArrowLeft aria-hidden="true" size={17} />
        Kembali ke daftar stok
      </Link>

      <div>
        <h1 id="stock-detail-title" className="text-2xl font-semibold text-on-surface">
          {product.name}
        </h1>
        <p className="mt-1 font-mono text-xs text-on-surface-variant">{product.sku}</p>
      </div>

      <div className="grid gap-3 sm:grid-cols-3">
        <Card className="p-4">
          <p className="text-xs text-on-surface-variant">Saldo Gudang</p>
          <p className="mt-1 text-lg font-semibold tabular-nums">
            {totals ? formatQuantity(totals.warehouse, unitCode) : "—"}
          </p>
        </Card>
        <Card className="p-4">
          <p className="text-xs text-on-surface-variant">Saldo Toko</p>
          <p className="mt-1 text-lg font-semibold tabular-nums">
            {totals ? formatQuantity(totals.store, unitCode) : "—"}
          </p>
        </Card>
        <Card className="p-4">
          <p className="text-xs text-on-surface-variant">Total stok</p>
          <p className="mt-1 text-lg font-semibold tabular-nums">
            {totals ? formatQuantity(totals.total, unitCode) : "—"}
          </p>
          {totals?.value !== null && totals?.value !== undefined ? (
            <p className="mt-1 text-sm text-on-surface-variant tabular-nums">
              Nilai {formatRupiah(totals.value)}
            </p>
          ) : null}
        </Card>
      </div>

      {notice ? (
        <p role="status" className="rounded-sm bg-success-container px-4 py-3 text-sm text-on-success-container">
          {notice}
        </p>
      ) : null}

      <div className="flex gap-2" role="tablist" aria-label="Bagian detail stok">
        <Button
          variant={tab === "batch" ? "primary" : "outlined"}
          aria-selected={tab === "batch"}
          role="tab"
          onClick={() => setTab("batch")}
        >
          Batch
        </Button>
        <Button
          variant={tab === "card" ? "primary" : "outlined"}
          aria-selected={tab === "card"}
          role="tab"
          onClick={() => setTab("card")}
        >
          Kartu Stok
        </Button>
      </div>

      {tab === "batch" ? (
        <div className="space-y-4">
          <Card className="grid gap-3 p-4 sm:grid-cols-2 sm:p-5">
            <SelectField
              label="Filter lokasi batch"
              value={batchLocation}
              onChange={(event) => {
                setBatchLocation(event.target.value as StockLocationFilter);
                setBatchPage({ key: "", offset: 0 });
              }}
            >
              <option value="ALL">Semua lokasi</option>
              <option value="WAREHOUSE">Gudang</option>
              <option value="STORE">Toko</option>
            </SelectField>
            <SelectField
              label="Filter status batch"
              value={batchStatus}
              onChange={(event) => {
                setBatchStatus(event.target.value as StockBatchListFilter);
                setBatchPage({ key: "", offset: 0 });
              }}
            >
              <option value="ALL">Semua status</option>
              <option value="AVAILABLE">Tersedia</option>
              <option value="QUARANTINE">Karantina</option>
              <option value="DAMAGED">Rusak</option>
              <option value="EXPIRED">Kedaluwarsa</option>
            </SelectField>
          </Card>

          {batchLoading ? (
            <div className="space-y-3" role="status" aria-label="Memuat batch">
              <Skeleton className="h-16 w-full" />
              <Skeleton className="h-16 w-full" />
              <Skeleton className="h-16 w-full" />
            </div>
          ) : batchError ? (
            <ErrorState
              description={batchError}
              onRetry={() => setReloadBatches((current) => current + 1)}
            />
          ) : batches.length === 0 ? (
            <Card>
              <EmptyState
                title="Belum ada batch"
                description="Batch stok produk ini akan muncul setelah stok awal atau pembelian dicatat."
              />
            </Card>
          ) : (
            <>
              <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
                <table className="w-full border-collapse text-left text-sm">
                  <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                    <tr>
                      {["Kode batch", "Kedaluwarsa", "Status", "HPP", "Gudang", "Toko", "Total", ...(isAdmin ? ["Aksi"] : [])].map(
                        (heading) => (
                          <th key={heading} scope="col" className="px-4 py-3 font-medium">
                            {heading}
                          </th>
                        ),
                      )}
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-outline-variant">
                    {batches.map((batch) => {
                      const remaining = expiryRemaining(batch.expiresAt);
                      return (
                        <tr key={batch.batchId} className="hover:bg-surface-container-low">
                          <td className="whitespace-nowrap px-4 py-3 font-mono text-xs">
                            {batch.batchCode}
                            {batch.fifoRank !== null ? (
                              <span className="mt-1 block font-sans text-xs text-on-surface-variant">
                                Urutan FIFO {batch.fifoRank}
                              </span>
                            ) : null}
                          </td>
                          <td className="whitespace-nowrap px-4 py-3">
                            <div>{formatExpiryDate(batch.expiresAt)}</div>
                            {remaining ? (
                              <div className="mt-1">
                                <StatusBadge kind={remaining.kind}>{remaining.text}</StatusBadge>
                              </div>
                            ) : null}
                          </td>
                          <td className="px-4 py-3">{batchStatusBadge(batch.status)}</td>
                          <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                            {formatRupiah(batch.unitCost)}
                          </td>
                          <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                            {formatQuantity(batch.warehouseQty, unitCode)}
                          </td>
                          <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                            {formatQuantity(batch.storeQty, unitCode)}
                          </td>
                          <td className="whitespace-nowrap px-4 py-3 font-semibold tabular-nums">
                            {formatQuantity(batch.totalQty, unitCode)}
                          </td>
                          {isAdmin ? (
                            <td className="px-4 py-2">
                              <Button variant="tonal" onClick={() => openStatusModal(batch)}>
                                <Pencil aria-hidden="true" size={16} />
                                Ubah status
                              </Button>
                            </td>
                          ) : null}
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>

              <div className="space-y-3 lg:hidden">
                {batches.map((batch) => {
                  const remaining = expiryRemaining(batch.expiresAt);
                  return (
                    <Card key={batch.batchId} className="space-y-3 p-4">
                      <div className="flex items-start justify-between gap-3">
                        <div>
                          <h2 className="font-mono text-sm font-semibold text-on-surface">
                            {batch.batchCode}
                          </h2>
                          <p className="mt-1 text-xs text-on-surface-variant">
                            Kedaluwarsa {formatExpiryDate(batch.expiresAt)}
                          </p>
                        </div>
                        {batchStatusBadge(batch.status)}
                      </div>
                      {remaining ? <StatusBadge kind={remaining.kind}>{remaining.text}</StatusBadge> : null}
                      <dl className="grid grid-cols-3 gap-3 border-t border-outline-variant pt-3 text-sm">
                        <div>
                          <dt className="text-xs text-on-surface-variant">Gudang</dt>
                          <dd className="mt-1 tabular-nums">
                            {formatQuantity(batch.warehouseQty, unitCode)}
                          </dd>
                        </div>
                        <div>
                          <dt className="text-xs text-on-surface-variant">Toko</dt>
                          <dd className="mt-1 tabular-nums">
                            {formatQuantity(batch.storeQty, unitCode)}
                          </dd>
                        </div>
                        <div>
                          <dt className="text-xs text-on-surface-variant">HPP</dt>
                          <dd className="mt-1 tabular-nums">{formatRupiah(batch.unitCost)}</dd>
                        </div>
                      </dl>
                      {isAdmin ? (
                        <Button variant="tonal" className="w-full" onClick={() => openStatusModal(batch)}>
                          <Pencil aria-hidden="true" size={16} />
                          Ubah status
                        </Button>
                      ) : null}
                    </Card>
                  );
                })}
              </div>

              <div className="flex items-center justify-between gap-3">
                <p className="text-sm text-on-surface-variant">
                  Menampilkan {batchTotal === 0 ? 0 : batchOffset + 1}–
                  {batchOffset + batches.length} dari {batchTotal} batch
                </p>
                <div className="flex gap-2">
                  <Button
                    variant="outlined"
                    disabled={batchOffset === 0 || batchLoading}
                    onClick={() =>
                      setBatchPage({
                        key: batchFilterKey,
                        offset: Math.max(0, batchOffset - PAGE_SIZE),
                      })
                    }
                  >
                    Sebelumnya
                  </Button>
                  <Button
                    variant="outlined"
                    disabled={batchOffset + batches.length >= batchTotal || batchLoading}
                    onClick={() =>
                      setBatchPage({ key: batchFilterKey, offset: batchOffset + PAGE_SIZE })
                    }
                  >
                    Selanjutnya
                  </Button>
                </div>
              </div>
            </>
          )}
        </div>
      ) : (
        <div className="space-y-4">
          <Card className="p-4 sm:p-5">
            <SelectField
              label="Filter lokasi kartu stok"
              value={cardLocation}
              onChange={(event) => {
                setCardLocation(event.target.value as StockLocationFilter);
                setCardPage({ key: "", offset: 0 });
              }}
            >
              <option value="ALL">Semua lokasi</option>
              <option value="WAREHOUSE">Gudang</option>
              <option value="STORE">Toko</option>
            </SelectField>
          </Card>

          {cardLoading ? (
            <div className="space-y-3" role="status" aria-label="Memuat kartu stok">
              <Skeleton className="h-16 w-full" />
              <Skeleton className="h-16 w-full" />
              <Skeleton className="h-16 w-full" />
            </div>
          ) : cardError ? (
            <ErrorState
              description={cardError}
              onRetry={() => setReloadCards((current) => current + 1)}
            />
          ) : cards.length === 0 ? (
            <Card>
              <EmptyState
                title="Belum ada pergerakan"
                description="Pergerakan stok produk ini akan tercatat di kartu stok."
              />
            </Card>
          ) : (
            <>
              <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
                <table className="w-full border-collapse text-left text-sm">
                  <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                    <tr>
                      {["Waktu", "Jenis", "Lokasi", "Perubahan", "Saldo setelah", "Referensi", "Alasan"].map(
                        (heading) => (
                          <th key={heading} scope="col" className="px-4 py-3 font-medium">
                            {heading}
                          </th>
                        ),
                      )}
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-outline-variant">
                    {cards.map((card) => (
                      <tr key={card.movementId} className="hover:bg-surface-container-low">
                        <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                          {card.movementAtWib}
                        </td>
                        <td className="px-4 py-3">
                          {MOVEMENT_LABEL[card.movementType] ?? card.movementType}
                          <span className="mt-1 block font-mono text-xs text-on-surface-variant">
                            {card.batchCode}
                          </span>
                        </td>
                        <td className="px-4 py-3">{card.locationName}</td>
                        <td className="whitespace-nowrap px-4 py-3 font-semibold tabular-nums">
                          {signedQuantity(card.quantityDelta, unitCode)}
                        </td>
                        <td className="whitespace-nowrap px-4 py-3 tabular-nums">
                          {formatQuantity(card.balanceAfter, unitCode)}
                        </td>
                        <td className="px-4 py-3 text-xs">
                          {card.referenceType
                            ? `${REFERENCE_LABEL[card.referenceType] ?? card.referenceType}${card.referenceId ? ` · ${card.referenceId}` : ""}`
                            : "-"}
                        </td>
                        <td className="px-4 py-3 text-on-surface-variant">{card.reason ?? "-"}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>

              <div className="space-y-3 lg:hidden">
                {cards.map((card) => (
                  <Card key={card.movementId} className="space-y-2 p-4 text-sm">
                    <div className="flex items-start justify-between gap-3">
                      <h2 className="font-semibold text-on-surface">
                        {MOVEMENT_LABEL[card.movementType] ?? card.movementType}
                      </h2>
                      <span className="whitespace-nowrap font-semibold tabular-nums">
                        {signedQuantity(card.quantityDelta, unitCode)}
                      </span>
                    </div>
                    <p className="text-on-surface-variant tabular-nums">
                      {card.movementAtWib} · {card.locationName} · {card.batchCode}
                    </p>
                    <p className="tabular-nums">
                      Saldo setelah {formatQuantity(card.balanceAfter, unitCode)}
                    </p>
                    {card.reason ? (
                      <p className="text-on-surface-variant">{card.reason}</p>
                    ) : null}
                  </Card>
                ))}
              </div>

              <div className="flex items-center justify-between gap-3">
                <p className="text-sm text-on-surface-variant">
                  Menampilkan {cardTotal === 0 ? 0 : cardOffset + 1}–
                  {cardOffset + cards.length} dari {cardTotal} pergerakan
                </p>
                <div className="flex gap-2">
                  <Button
                    variant="outlined"
                    disabled={cardOffset === 0 || cardLoading}
                    onClick={() =>
                      setCardPage({
                        key: cardFilterKey,
                        offset: Math.max(0, cardOffset - PAGE_SIZE),
                      })
                    }
                  >
                    Sebelumnya
                  </Button>
                  <Button
                    variant="outlined"
                    disabled={cardOffset + cards.length >= cardTotal || cardLoading}
                    onClick={() =>
                      setCardPage({ key: cardFilterKey, offset: cardOffset + PAGE_SIZE })
                    }
                  >
                    Selanjutnya
                  </Button>
                </div>
              </div>
            </>
          )}
        </div>
      )}

      <Modal
        open={editingBatch !== null}
        onClose={() => {
          if (!savingStatus) setEditingBatch(null);
        }}
        title="Ubah status batch"
        description={editingBatch ? `Batch ${editingBatch.batchCode}` : undefined}
      >
        {statusError ? (
          <p role="alert" className="mb-4 rounded-sm bg-error-container p-3 text-sm text-on-error-container">
            {statusError}
          </p>
        ) : null}
        <div className="space-y-4">
          <SelectField
            label="Status baru"
            value={newStatus}
            onChange={(event) => setNewStatus(event.target.value as StockBatchStatus)}
          >
            {BATCH_STATUSES.map((status) => (
              <option key={status} value={status}>
                {BATCH_STATUS_LABEL[status]}
              </option>
            ))}
          </SelectField>
          <TextareaField
            label="Alasan perubahan status"
            value={reason}
            onChange={(event) => {
              setReason(event.target.value);
              setReasonError(null);
            }}
            error={reasonError ?? undefined}
            placeholder="Contoh: kemasan rusak saat diterima"
          />
          <div className="flex justify-end gap-3">
            <Button variant="outlined" disabled={savingStatus} onClick={() => setEditingBatch(null)}>
              Batal
            </Button>
            <Button disabled={savingStatus} onClick={() => void submitStatus()}>
              {savingStatus ? "Menyimpan..." : "Simpan status"}
            </Button>
          </div>
        </div>
      </Modal>
    </section>
  );
}
