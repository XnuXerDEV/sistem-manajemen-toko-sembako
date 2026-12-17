import { useEffect, useMemo, useState } from "react";
import { Link, useParams } from "react-router-dom";
import { ArrowLeft, Check, Save, X } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Modal } from "../components/ui/Modal";
import { SelectField, TextareaField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { usePayloadIdempotencyKey } from "../utils/idempotency";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  getProduct,
  getProductLookups,
} from "../services/productService";
import {
  approveStockCount,
  cancelStockCount,
  getStockCount,
  saveStockCount,
  StockServiceError,
  type StockCountApproveResult,
  type StockCountDetail,
  type StockCountDetailItem,
} from "../services/stockService";
import { formatDateTimeWIB, formatQuantity, formatRupiah } from "../utils/formatters";
import { countStatusBadge } from "./StockCountsPage";

type LocalFilter = "ALL" | "UNFILLED" | "DIFF";

interface EditableRow {
  item: StockCountDetailItem;
  physicalText: string;
  reasonText: string;
  error: string | null;
}

function message(error: unknown, fallback: string): string {
  return error instanceof StockServiceError ? error.message : fallback;
}

function formatExpiry(value: string | null): string {
  if (!value) return "-";
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(value);
  return match ? `${match[3]}-${match[2]}-${match[1]}` : value;
}

function parsePhysical(text: string): number | null {
  const trimmed = text.trim().replace(",", ".");
  if (!/^\d+(?:\.\d{1,3})?$/.test(trimmed)) return null;
  const value = Number(trimmed);
  return Number.isFinite(value) && value >= 0 ? value : null;
}

function batchStatusBadge(status: string) {
  if (status === "AVAILABLE") return null;
  if (status === "QUARANTINE") return <StatusBadge kind="warning">Karantina</StatusBadge>;
  if (status === "DAMAGED") return <StatusBadge kind="error">Rusak</StatusBadge>;
  if (status === "EXPIRED") return <StatusBadge kind="error">Kedaluwarsa</StatusBadge>;
  return null;
}

function signedValue(value: number): string {
  const formatted = formatRupiah(String(Math.abs(Math.round(value)).toString()));
  if (value > 0) return `+${formatted}`;
  if (value < 0) return `-${formatted.replace(/^-/, "")}`;
  return formatted;
}

export function StockCountDetailPage() {
  const { countId = "" } = useParams();
  const { user } = useAuth();
  const isAdmin = user?.role === "ADMIN";

  const [detail, setDetail] = useState<StockCountDetail | null>(null);
  const [rows, setRows] = useState<EditableRow[]>([]);
  const [savedSnapshot, setSavedSnapshot] = useState<Map<string, string>>(new Map());
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [reload, setReload] = useState(0);
  const [allowFractionByProduct, setAllowFractionByProduct] = useState<Map<string, boolean>>(
    new Map(),
  );

  const [localFilter, setLocalFilter] = useState<LocalFilter>("ALL");
  const [saving, setSaving] = useState(false);
  const [saveError, setSaveError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);

  const [approveOpen, setApproveOpen] = useState(false);
  const [approveError, setApproveError] = useState<string | null>(null);
  const [approveResult, setApproveResult] = useState<StockCountApproveResult | null>(null);
  const [approving, setApproving] = useState(false);
  const approveKey = usePayloadIdempotencyKey();

  const [cancelOpen, setCancelOpen] = useState(false);
  const [cancelReason, setCancelReason] = useState("");
  const [cancelReasonError, setCancelReasonError] = useState<string | null>(null);
  const [cancelError, setCancelError] = useState<string | null>(null);
  const [cancelling, setCancelling] = useState(false);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void getStockCount(countId)
      .then((result) => {
        if (!active) return;
        setDetail(result);
        setRows(
          result.items.map((item) => ({
            item,
            physicalText: item.physicalQty ?? "",
            reasonText: item.reason ?? "",
            error: null,
          })),
        );
        setSavedSnapshot(
          new Map(
            result.items.map((item) => [
              item.itemId,
              `${item.physicalQty ?? ""}|${item.reason ?? ""}`,
            ]),
          ),
        );
      })
      .catch((err: unknown) => {
        if (active) setError(message(err, "Gagal memuat detail opname."));
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [countId, reload]);

  // Info pecahan per produk (best effort; validasi akhir tetap RPC).
  useEffect(() => {
    if (!detail || detail.items.length === 0) return;
    let active = true;
    void (async () => {
      try {
        const lookups = await getProductLookups();
        const unitsById = new Map(lookups.units.map((u) => [u.id, u]));
        const productIds = [...new Set(detail.items.map((i) => i.productId))];
        const entries = await Promise.all(
          productIds.map(async (pid) => {
            const prod = await getProduct(pid);
            return [pid, unitsById.get(prod.base_unit_id)?.allow_fraction ?? true] as const;
          }),
        );
        if (active) setAllowFractionByProduct(new Map(entries));
      } catch {
        if (active) setAllowFractionByProduct(new Map());
      }
    })();
    return () => {
      active = false;
    };
  }, [detail]);

  const editable = isAdmin && detail?.status === "IN_PROGRESS";

  const rowStats = useMemo(() => {
    let filled = 0;
    let diffCount = 0;
    let totalValue = 0;
    let missingReason = 0;
    for (const row of rows) {
      const physical = parsePhysical(row.physicalText);
      if (row.physicalText.trim() !== "" && physical !== null) {
        filled += 1;
        const system = Number(row.item.systemQty);
        const diff = physical - system;
        if (diff !== 0) {
          diffCount += 1;
          totalValue += Math.round(diff * Number(row.item.unitCost));
          if (row.reasonText.trim().length < 3) missingReason += 1;
        }
      }
    }
    return { filled, diffCount, totalValue, missingReason };
  }, [rows]);

  const dirtyRows = useMemo(
    () =>
      rows.filter(
        (row) =>
          savedSnapshot.get(row.item.itemId) !==
          `${row.physicalText}|${row.reasonText}`,
      ),
    [rows, savedSnapshot],
  );

  const unfilledCount = rows.length - rowStats.filled;
  const approveBlockers: string[] = [];
  if (unfilledCount > 0) approveBlockers.push(`${unfilledCount} baris belum diisi fisiknya`);
  if (rowStats.missingReason > 0)
    approveBlockers.push(`${rowStats.missingReason} baris berselisih tanpa alasan`);
  if (dirtyRows.length > 0) approveBlockers.push("ada perubahan belum disimpan");
  const canApprove = editable && approveBlockers.length === 0 && rows.length > 0;

  useEffect(() => {
    if (!editable || dirtyRows.length === 0) return;
    const handler = (event: BeforeUnloadEvent) => {
      event.preventDefault();
      event.returnValue = "";
    };
    window.addEventListener("beforeunload", handler);
    return () => window.removeEventListener("beforeunload", handler);
  }, [editable, dirtyRows.length]);

  const visibleRows = rows.filter((row) => {
    if (localFilter === "UNFILLED") return row.physicalText.trim() === "";
    if (localFilter === "DIFF") {
      const physical = parsePhysical(row.physicalText);
      return physical !== null && physical !== Number(row.item.systemQty);
    }
    return true;
  });

  const updateRow = (itemId: string, patch: Partial<EditableRow>) =>
    setRows((current) =>
      current.map((row) =>
        row.item.itemId === itemId ? { ...row, ...patch, error: patch.error ?? null } : row,
      ),
    );

  const saveRows = async () => {
    setSaveError(null);
    setNotice(null);
    let valid = true;
    const next = rows.map((row) => {
      let err: string | null = null;
      const dirty =
        savedSnapshot.get(row.item.itemId) !== `${row.physicalText}|${row.reasonText}`;
      if (dirty) {
        const physical = parsePhysical(row.physicalText);
        const allowFraction = allowFractionByProduct.get(row.item.productId);
        if (row.physicalText.trim() === "") {
          err = "Isi kuantitas fisik atau kembalikan seperti tersimpan.";
        } else if (physical === null) {
          err = "Kuantitas fisik harus >= 0 dengan maksimal 3 angka desimal.";
        } else if (allowFraction === false && !Number.isInteger(physical)) {
          err = "Satuan produk ini tidak mengizinkan pecahan.";
        } else if (row.reasonText.trim().length > 500) {
          err = "Alasan maksimal 500 karakter.";
        }
      }
      if (err) valid = false;
      return { ...row, error: err };
    });
    setRows(next);
    if (!valid) return;

    setSaving(true);
    try {
      await saveStockCount({
        countId,
        items: dirtyRows.map((row) => ({
          batchId: row.item.batchId,
          physicalQty: row.physicalText.trim().replace(",", "."),
          reason: row.reasonText.trim() || null,
        })),
      });
      setReload((c) => c + 1);
      setNotice("Hitungan tersimpan.");
    } catch (err) {
      setSaveError(message(err, "Gagal menyimpan hitungan opname."));
    } finally {
      setSaving(false);
    }
  };

  const submitApprove = async () => {
    setApproveError(null);
    setApproving(true);
    try {
      const payload = { countId };
      const result = await approveStockCount({
        ...payload,
        idempotencyKey: approveKey.get(payload),
      });
      setApproveResult(result);
      approveKey.reset();
      setApproveOpen(false);
      setNotice(`Opname disetujui. Total selisih nilai ${signedValue(Number(result.totalDifferenceValue))}.`);
      setReload((c) => c + 1);
    } catch (err) {
      if (err instanceof StockServiceError && err.code === "IDE01") {
        setApproveError(err.message);
      } else if (err instanceof StockServiceError && err.code === "STK02") {
        const batchCode =
          typeof err.details?.batch_code === "string" ? err.details.batch_code : null;
        setApproveError(
          `Penyesuaian membuat stok minus; periksa kembali hitungan${batchCode ? ` (batch ${batchCode})` : ""}.`,
        );
      } else {
        setApproveError(message(err, "Gagal menyetujui opname."));
      }
      setApproveOpen(false);
    } finally {
      setApproving(false);
    }
  };

  const submitCancel = async () => {
    if (cancelReason.trim().length < 3) {
      setCancelReasonError("Alasan pembatalan wajib diisi minimal 3 karakter.");
      return;
    }
    setCancelling(true);
    setCancelError(null);
    setCancelReasonError(null);
    try {
      await cancelStockCount({ countId, reason: cancelReason.trim() });
      setCancelOpen(false);
      setCancelReason("");
      setReload((c) => c + 1);
    } catch (err) {
      setCancelError(message(err, "Gagal membatalkan opname."));
    } finally {
      setCancelling(false);
    }
  };

  if (loading) {
    return (
      <section className="mx-auto max-w-6xl space-y-3" role="status" aria-label="Memuat detail opname">
        <Skeleton className="h-10 w-64" />
        <Skeleton className="h-32 w-full" />
        <Skeleton className="h-64 w-full" />
      </section>
    );
  }

  if (error || !detail) {
    return (
      <section className="mx-auto max-w-6xl">
        <ErrorState
          description={error ?? "Opname tidak ditemukan."}
          onRetry={() => setReload((c) => c + 1)}
        />
      </section>
    );
  }

  const diffOf = (row: EditableRow): number | null => {
    if (row.physicalText.trim() === "") return null;
    const physical = parsePhysical(row.physicalText);
    return physical === null ? null : physical - Number(row.item.systemQty);
  };

  const diffLabel = (row: EditableRow): { text: string; className: string } => {
    if (row.physicalText.trim() === "") {
      return { text: "Belum diisi", className: "text-on-surface-variant" };
    }
    const diff = diffOf(row);
    if (diff === null) return { text: "Tidak valid", className: "font-semibold text-error" };
    if (diff === 0)
      return {
        text: `${formatQuantity("0", row.item.unitCode)} (sesuai)`,
        className: "text-on-surface-variant",
      };
    return diff < 0
      ? {
          text: `${formatQuantity(String(diff), row.item.unitCode)} (kurang)`,
          className: "font-semibold text-error",
        }
      : {
          text: `+${formatQuantity(String(diff), row.item.unitCode)} (lebih)`,
          className: "font-semibold text-success",
        };
  };

  const valueDiffOf = (row: EditableRow): number | null => {
    const diff = diffOf(row);
    return diff === null ? null : Math.round(diff * Number(row.item.unitCost));
  };

  const renderRowFields = (row: EditableRow) => {
    const diff = diffOf(row);
    const valueDiff = valueDiffOf(row);
    const needsReason = diff !== null && diff !== 0;
    return (
      <>
        <div>
          <p className="font-medium text-on-surface">{row.item.productName}</p>
          <p className="font-mono text-xs text-on-surface-variant">{row.item.sku}</p>
          <p className="mt-1 font-mono text-xs">Batch {row.item.batchCode}</p>
          {batchStatusBadge(row.item.batchStatus)}
          <p className="mt-1 text-xs text-on-surface-variant">
            Kedaluwarsa {formatExpiry(row.item.expiresAt)} · {row.item.unitName}
          </p>
        </div>
        <div>
          <p className="text-xs text-on-surface-variant">Saldo sistem</p>
          <p className="mt-1 tabular-nums">
            {formatQuantity(row.item.systemQty, row.item.unitCode)}
          </p>
        </div>
        <div>
          <label htmlFor={`fisik-${row.item.itemId}`} className="text-xs font-semibold text-on-surface">
            Fisik {needsReason ? "*" : ""}
          </label>
          {editable ? (
            <input
              id={`fisik-${row.item.itemId}`}
              type="text"
              inputMode="decimal"
              value={row.physicalText}
              disabled={saving}
              onChange={(event) =>
                updateRow(row.item.itemId, { physicalText: event.target.value })
              }
              className="mt-1 min-h-11 w-full rounded-sm border border-outline-variant bg-surface-container-lowest px-3 tabular-nums"
              aria-label={`Kuantitas fisik ${row.item.batchCode}`}
            />
          ) : (
            <p className="mt-1 tabular-nums">
              {row.item.physicalQty !== null
                ? formatQuantity(row.item.physicalQty, row.item.unitCode)
                : "-"}
            </p>
          )}
        </div>
        <div>
          <p className="text-xs text-on-surface-variant">Selisih</p>
          <p className={`mt-1 tabular-nums ${diffLabel(row).className}`}>{diffLabel(row).text}</p>
        </div>
        <div>
          <label htmlFor={`alasan-${row.item.itemId}`} className="text-xs font-semibold text-on-surface">
            Alasan {needsReason ? "(wajib)" : ""}
          </label>
          {editable ? (
            <input
              id={`alasan-${row.item.itemId}`}
              type="text"
              value={row.reasonText}
              disabled={saving}
              onChange={(event) =>
                updateRow(row.item.itemId, { reasonText: event.target.value })
              }
              className="mt-1 min-h-11 w-full rounded-sm border border-outline-variant bg-surface-container-lowest px-3"
              aria-label={`Alasan ${row.item.batchCode}`}
              placeholder={needsReason ? "Wajib untuk selisih" : "Opsional"}
            />
          ) : (
            <p className="mt-1">{row.item.reason ?? "-"}</p>
          )}
        </div>
        <div>
          <p className="text-xs text-on-surface-variant">HPP</p>
          <p className="mt-1 tabular-nums">{formatRupiah(row.item.unitCost)}</p>
          <p className="mt-1 text-xs text-on-surface-variant">Selisih nilai</p>
          <p className="tabular-nums">
            {valueDiff === null ? "-" : signedValue(valueDiff)}
          </p>
        </div>
        {row.error ? (
          <p role="alert" className="text-sm font-medium text-error">
            {row.error}
          </p>
        ) : null}
      </>
    );
  };

  return (
    <section className="mx-auto max-w-6xl space-y-5" aria-labelledby="count-detail-title">
      <Link
        to="/stok/opname"
        className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
        onClick={(event) => {
          if (dirtyRows.length > 0 && !window.confirm("Ada perubahan belum disimpan. Tinggalkan halaman?")) {
            event.preventDefault();
          }
        }}
      >
        <ArrowLeft aria-hidden="true" size={17} />
        Kembali ke daftar opname
      </Link>

      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h1 id="count-detail-title" className="font-mono text-2xl font-semibold text-on-surface">
            {detail.docNumber}
          </h1>
          <p className="mt-1 text-sm text-on-surface-variant tabular-nums">
            {detail.locationName} · {formatDateTimeWIB(detail.startedAt)} · oleh{" "}
            {detail.startedByName ?? "-"}
          </p>
          {detail.note ? <p className="mt-1 text-sm text-on-surface-variant">Catatan: {detail.note}</p> : null}
          {detail.status === "APPROVED" ? (
            <p className="mt-1 text-sm text-on-surface-variant">
              Disetujui oleh {detail.decidedByName ?? "-"}
              {detail.decidedAt ? ` · ${formatDateTimeWIB(detail.decidedAt)}` : ""}
            </p>
          ) : null}
          {detail.status === "CANCELLED" ? (
            <p className="mt-1 text-sm text-on-surface-variant">
              Dibatalkan oleh {detail.decidedByName ?? "-"}: {detail.cancelReason ?? "-"}
            </p>
          ) : null}
        </div>
        {countStatusBadge(detail.status)}
      </div>

      {notice ? (
        <p role="status" className="rounded-sm bg-success-container px-4 py-3 text-sm text-on-success-container">
          {notice}
        </p>
      ) : null}
      {saveError ? (
        <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
          {saveError}
        </p>
      ) : null}
      {approveError ? (
        <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
          {approveError}
        </p>
      ) : null}

      {approveResult ? (
        <Card className="space-y-3 p-4 sm:p-5">
          <h2 className="font-semibold text-on-surface">Hasil penyesuaian stok</h2>
          <p className="text-sm tabular-nums">
            Total selisih nilai:{" "}
            <span className="font-semibold">{signedValue(Number(approveResult.totalDifferenceValue))}</span>{" "}
            dari {approveResult.differenceCount} baris berselisih.
          </p>
          <ul className="space-y-1 text-sm">
            {approveResult.items
              .filter((item) => item.movementType !== null)
              .map((item) => (
                <li key={item.itemId} className="tabular-nums">
                  <span className="font-mono">{item.batchCode}</span> · selisih{" "}
                  {formatQuantity(item.difference)} ·{" "}
                  {item.movementType === "ADJUSTMENT_IN" ? "Penyesuaian masuk" : "Penyesuaian keluar"} ·{" "}
                  {signedValue(Number(item.valueDifference))}
                </li>
              ))}
          </ul>
        </Card>
      ) : null}

      <div className="flex flex-wrap items-center justify-between gap-3">
        <p className="text-sm text-on-surface-variant tabular-nums" role="status">
          {rowStats.filled} dari {rows.length} baris terisi
          {editable && dirtyRows.length > 0 ? " · ada perubahan belum disimpan" : ""}
        </p>
        {editable ? (
          <SelectField
            label="Tampilkan baris"
            value={localFilter}
            onChange={(event) => setLocalFilter(event.target.value as LocalFilter)}
            className="w-48"
          >
            <option value="ALL">Semua</option>
            <option value="UNFILLED">Belum diisi</option>
            <option value="DIFF">Berselisih</option>
          </SelectField>
        ) : null}
      </div>

      {rows.length === 0 ? (
        <Card>
          <EmptyState title="Tidak ada item" description="Snapshot opname kosong." />
        </Card>
      ) : visibleRows.length === 0 ? (
        <Card>
          <EmptyState title="Tidak ada baris sesuai filter" description="Ubah filter tampilan baris." />
        </Card>
      ) : (
        <>
          <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
            <table className="w-full border-collapse text-left text-sm">
              <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                <tr>
                  {["Produk & Batch", "Saldo sistem", "Fisik", "Selisih", "Alasan", "HPP & Selisih Nilai"].map(
                    (heading) => (
                      <th key={heading} scope="col" className="px-4 py-3 font-medium">
                        {heading}
                      </th>
                    ),
                  )}
                </tr>
              </thead>
              <tbody className="divide-y divide-outline-variant">
                {visibleRows.map((row) => {
                  const fields = renderRowFields(row).props.children as React.ReactNode[];
                  return (
                    <tr key={row.item.itemId} className="align-top hover:bg-surface-container-low">
                      <td className="px-4 py-3">{fields[0]}</td>
                      <td className="px-4 py-3">{fields[1]}</td>
                      <td className="px-4 py-3">{fields[2]}</td>
                      <td className="px-4 py-3">{fields[3]}</td>
                      <td className="px-4 py-3">{fields[4]}</td>
                      <td className="px-4 py-3">
                        {fields[5]}
                        {fields[6]}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>

          <div className="space-y-3 lg:hidden">
            {visibleRows.map((row) => (
              <Card key={row.item.itemId} className="space-y-3 p-4">
                {renderRowFields(row)}
              </Card>
            ))}
          </div>
        </>
      )}

      {editable ? (
        <div className="space-y-3">
          {approveBlockers.length > 0 ? (
            <p className="text-sm text-on-surface-variant">
              Belum bisa disetujui: {approveBlockers.join("; ")}.
            </p>
          ) : null}
          <div className="flex flex-wrap gap-2">
            <Button
              variant="outlined"
              icon={<Save aria-hidden="true" size={17} />}
              disabled={saving || dirtyRows.length === 0}
              onClick={() => void saveRows()}
            >
              {saving ? "Menyimpan..." : "Simpan"}
            </Button>
            <Button
              icon={<Check aria-hidden="true" size={17} />}
              disabled={!canApprove || approving}
              onClick={() => setApproveOpen(true)}
            >
              Setujui & Sesuaikan Stok
            </Button>
            <Button
              variant="danger"
              icon={<X aria-hidden="true" size={17} />}
              disabled={cancelling}
              onClick={() => setCancelOpen(true)}
            >
              Batalkan Opname
            </Button>
          </div>
        </div>
      ) : null}

      <Modal
        open={approveOpen}
        onClose={() => {
          if (!approving) setApproveOpen(false);
        }}
        title="Setujui opname?"
        description={detail.docNumber}
        variant="warning"
      >
        <div className="space-y-4">
          <p className="text-sm text-on-surface-variant">
            {rowStats.diffCount} baris berselisih dengan total selisih nilai{" "}
            <span className="font-semibold tabular-nums text-on-surface">
              {signedValue(rowStats.totalValue)}
            </span>{" "}
            (perkiraan dari layar; hasil resmi dari server). Stok akan berubah dan
            tidak bisa dibatalkan.
          </p>
          <div className="flex justify-end gap-3">
            <Button variant="outlined" disabled={approving} onClick={() => setApproveOpen(false)}>
              Kembali periksa
            </Button>
            <Button disabled={approving} onClick={() => void submitApprove()}>
              {approving ? "Menerapkan..." : "Ya, setujui & sesuaikan"}
            </Button>
          </div>
        </div>
      </Modal>

      <Modal
        open={cancelOpen}
        onClose={() => {
          if (!cancelling) setCancelOpen(false);
        }}
        title="Batalkan opname?"
        description={detail.docNumber}
        variant="warning"
      >
        {cancelError ? (
          <p role="alert" className="mb-4 rounded-sm bg-error-container p-3 text-sm text-on-error-container">
            {cancelError}
          </p>
        ) : null}
        <div className="space-y-4">
          <p className="text-sm text-on-surface-variant">
            Stok tidak akan berubah. Opname yang dibatalkan tidak dapat dilanjutkan.
          </p>
          <TextareaField
            label="Alasan pembatalan"
            value={cancelReason}
            error={cancelReasonError ?? undefined}
            onChange={(event) => {
              setCancelReason(event.target.value);
              setCancelReasonError(null);
            }}
            placeholder="Contoh: hitungan salah lokasi"
          />
          <div className="flex justify-end gap-3">
            <Button variant="outlined" disabled={cancelling} onClick={() => setCancelOpen(false)}>
              Kembali
            </Button>
            <Button variant="danger" disabled={cancelling} onClick={() => void submitCancel()}>
              {cancelling ? "Membatalkan..." : "Ya, batalkan opname"}
            </Button>
          </div>
        </div>
      </Modal>
    </section>
  );
}
