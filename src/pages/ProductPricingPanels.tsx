import { useEffect, useMemo, useState, type FormEvent } from "react";
import { AlertTriangle, ArrowRight, Plus, Pencil, Eye, EyeOff } from "lucide-react";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Modal } from "../components/ui/Modal";
import { SelectField, TextareaField, TextField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import type {
  Product,
  ProductConversion,
  Unit,
} from "../services/productService";
import {
  deactivateProductPrice,
  getPricingSettings,
  getProductCost,
  getProfileNames,
  listPriceHistory,
  listProductPrices,
  PricingServiceError,
  setMinimumMargin,
  setProductCost,
  setProductPrice,
  type MarginLowWarning,
  type PriceBelowCostWarning,
  type PriceHistory,
  type PriceType,
  type ProductCost,
  type ProductPrice,
  type PricingSettings,
} from "../services/pricingService";
import {
  formatDateTimeWIB,
  formatQuantity,
  formatRupiah,
} from "../utils/formatters";

interface PricingPanelProps {
  product: Product;
  units: Unit[];
  conversions: ProductConversion[];
  canWrite: boolean;
}

function expandDecimalNotation(value: string): string {
  const match = /^(\d+)(?:\.(\d*))?(?:e([+-]?\d+))?$/i.exec(value);
  if (!match) throw new RangeError("Format angka desimal tidak valid.");
  const integer = match[1];
  const fraction = match[2] ?? "";
  const digits = `${integer}${fraction}`;
  const position = integer.length + Number(match[3] ?? 0);
  if (!Number.isSafeInteger(position) || Math.abs(position) > 100) {
    throw new RangeError("Angka desimal di luar rentang tampilan.");
  }
  if (position <= 0) return `0.${"0".repeat(-position)}${digits}`;
  if (position >= digits.length) {
    return `${digits}${"0".repeat(position - digits.length)}`;
  }
  return `${digits.slice(0, position)}.${digits.slice(position)}`;
}

function errorText(error: unknown, fallback: string): string {
  return error instanceof PricingServiceError ? error.message : fallback;
}

function decimalToScaled(value: string, places: number): bigint {
  const plain = expandDecimalNotation(value.trim());
  const match = /^(\d+)(?:\.(\d*))?$/.exec(plain);
  if (!match) throw new RangeError("Format angka desimal tidak valid.");
  const fraction = match[2] ?? "";
  if (fraction.length > places) {
    throw new RangeError("Angka desimal melebihi presisi yang didukung.");
  }
  return BigInt(`${match[1]}${fraction.padEnd(places, "0")}`);
}

function ceilDecimalToRupiah(value: string): string {
  const match = /^(\d+)(?:\.(\d*))?$/.exec(expandDecimalNotation(value.trim()));
  if (!match) throw new RangeError("Format batas HPP tidak valid.");
  const whole = BigInt(match[1]);
  const fraction = match[2] ?? "";
  return String(whole + (/[^0]/.test(fraction) ? 1n : 0n));
}

function formatPercent(value: string): string {
  const parsed = Number(value);
  if (!Number.isFinite(parsed)) {
    throw new RangeError("Format persentase tidak valid.");
  }
  return `${new Intl.NumberFormat("id-ID", {
    maximumFractionDigits: 2,
  }).format(parsed)}%`;
}

function unitTitle(unit: Unit | undefined): string {
  return unit ? `${unit.name} (${unit.code})` : "Satuan tidak ditemukan";
}

function factorForUnit(
  unitId: string,
  product: Product,
  conversions: ProductConversion[],
): string | null {
  if (unitId === product.base_unit_id) return "1";
  const conversion = conversions.find((item) => item.unit_id === unitId);
  return conversion ? String(conversion.factor_to_base) : null;
}

function belowCost(
  price: string,
  referenceCost: string | null,
  factor: string | null,
): boolean {
  if (referenceCost === null || factor === null) return false;
  const unitFactor = decimalToScaled(factor, 8);
  // Gunakan skala desimal eksak untuk lencana; server tetap penentu harga.
  return BigInt(price) * 100_000_000n < BigInt(referenceCost) * unitFactor;
}

function floorRupiah(referenceCost: string, factor: string): string {
  const scaled = BigInt(referenceCost) * decimalToScaled(factor, 8);
  const divisor = 100_000_000n;
  return String((scaled + divisor - 1n) / divisor);
}

function estimatedMarginPercent(
  price: string,
  referenceCost: string,
  factor: string,
): string | null {
  if (!/^\d+$/.test(price) || BigInt(price) <= 0n) return null;
  const scale = 100_000_000n;
  const priceScaled = BigInt(price) * scale;
  const marginHundredths =
    ((priceScaled - BigInt(referenceCost) * decimalToScaled(factor, 8)) *
      10_000n) /
    priceScaled;
  const negative = marginHundredths < 0n;
  const absolute = negative ? -marginHundredths : marginHundredths;
  const whole = (absolute / 100n)
    .toString()
    .replace(/\B(?=(\d{3})+(?!\d))/g, ".");
  const fraction = String(absolute % 100n).padStart(2, "0");
  return `${negative ? "-" : ""}${whole},${fraction}%`;
}

function orderPriceRows(rows: ProductPrice[]): ProductPrice[] {
  return [...rows].sort((a, b) => {
    if (a.price_type !== b.price_type) {
      return a.price_type === "NORMAL" ? -1 : 1;
    }
    if (a.price_type === "NORMAL") return 0;
    const aQuantity = decimalToScaled(a.min_quantity ?? "0", 3);
    const bQuantity = decimalToScaled(b.min_quantity ?? "0", 3);
    return aQuantity < bQuantity ? -1 : aQuantity > bQuantity ? 1 : 0;
  });
}

function PriceBelowCostBadge() {
  return <StatusBadge kind="warning">Harga di bawah modal</StatusBadge>;
}

function WarningNotice({
  warning,
}: {
  warning: MarginLowWarning;
}) {
  return (
    <div
      role="status"
      className="rounded-md border border-warning/30 bg-warning-container p-4 text-on-warning-container"
    >
      <div className="flex items-start gap-3">
        <AlertTriangle aria-hidden="true" className="mt-0.5 shrink-0" size={19} />
        <div>
          <p className="font-semibold">{warning.message}</p>
          <p className="mt-1 text-sm">
            Margin {formatPercent(warning.margin_percent)}; batas minimum{" "}
            {formatPercent(warning.min_margin_percent)}.
          </p>
        </div>
      </div>
    </div>
  );
}

function PriceFormDialog({
  open,
  productId,
  units,
  availableUnits,
  editing,
  product,
  conversions,
  referenceCost,
  onClose,
  onSaved,
}: {
  open: boolean;
  productId: string;
  units: Unit[];
  availableUnits: Unit[];
  editing: ProductPrice | null;
  product: Product;
  conversions: ProductConversion[];
  referenceCost: string;
  onClose: () => void;
  onSaved: (warnings: MarginLowWarning[]) => void;
}) {
  const [priceType, setPriceType] = useState<PriceType>("NORMAL");
  const [unitId, setUnitId] = useState("");
  const [minQuantity, setMinQuantity] = useState("");
  const [price, setPrice] = useState("");
  const [reason, setReason] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    if (!open) return;
    setPriceType(editing?.price_type ?? "NORMAL");
    setUnitId(editing?.unit_id ?? availableUnits[0]?.id ?? "");
    setMinQuantity(editing?.min_quantity ?? "");
    setPrice(editing?.price ?? "");
    setReason("");
    setError(null);
  }, [availableUnits, editing, open]);

  const unit = units.find((item) => item.id === unitId);
  const factor = factorForUnit(unitId, product, conversions);
  const floor =
    factor === null ? null : floorRupiah(referenceCost, factor);
  const estimatedMargin =
    factor === null
      ? null
      : estimatedMarginPercent(price.trim(), referenceCost, factor);
  const save = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setError(null);
    if (!unitId) {
      setError("Pilih satuan harga.");
      return;
    }
    if (priceType === "WHOLESALE" && unit && !unit.allow_fraction) {
      const quantity = minQuantity.trim();
      if (quantity.includes(".") && /[1-9]/.test(quantity.split(".")[1] ?? "")) {
        setError("Satuan ini hanya menerima jumlah minimum bilangan bulat.");
        return;
      }
    }
    setSaving(true);
    try {
      const warnings = await setProductPrice({
        productId,
        priceType,
        unitId,
        minQuantity: priceType === "NORMAL" ? null : minQuantity.trim(),
        price,
        reason,
      });
      onSaved(warnings);
    } catch (saveError) {
      setError(errorText(saveError, "Gagal menyimpan harga."));
    } finally {
      setSaving(false);
    }
  };

  return (
    <Modal
      open={open}
      onClose={() => {
        if (!saving) onClose();
      }}
      title={editing ? "Ubah Harga" : "Tambah Harga"}
      description={
        editing
          ? "Jenis, satuan, dan jumlah minimum tidak dapat diubah di tempat. Untuk mengganti kombinasi, nonaktifkan harga lama lalu tambahkan harga baru."
          : "Harga master harus memenuhi batas HPP dan aturan harga bertingkat."
      }
    >
      <form onSubmit={save} className="space-y-3">
        {error ? (
          <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
            {error}
          </p>
        ) : null}
        <SelectField
          label="Jenis harga"
          value={priceType}
          disabled={Boolean(editing)}
          onChange={(event) =>
            setPriceType(event.target.value as PriceType)
          }
        >
          <option value="NORMAL">Normal</option>
          <option value="WHOLESALE">Grosir</option>
        </SelectField>
        <SelectField
          label="Satuan"
          value={unitId}
          disabled={Boolean(editing)}
          onChange={(event) => setUnitId(event.target.value)}
        >
          <option value="">Pilih satuan</option>
          {(editing
            ? units.filter((item) => item.id === editing.unit_id)
            : availableUnits
          ).map((item) => (
            <option key={item.id} value={item.id}>
              {unitTitle(item)}
            </option>
          ))}
        </SelectField>
        {priceType === "WHOLESALE" ? (
          <TextField
            label={`Jumlah minimum (${unit?.code ?? "satuan"})`}
            type="number"
            min="0"
            value={minQuantity}
            disabled={Boolean(editing)}
            required
            inputMode="decimal"
            step={unit?.allow_fraction ? "0.001" : "1"}
            helperText={
              unit?.allow_fraction
                ? "Jumlah positif, maksimal 3 angka desimal."
                : "Satuan ini menggunakan jumlah bilangan bulat."
            }
            onChange={(event) => setMinQuantity(event.target.value)}
          />
        ) : null}
        <TextField
          label="Harga (Rp)"
          value={price}
          required
          inputMode="numeric"
          pattern="[0-9]+"
          helperText="Masukkan Rupiah bulat tanpa titik atau koma."
          onChange={(event) => setPrice(event.target.value)}
        />
        {floor !== null ? (
          <div className="rounded-sm bg-surface-container-low p-2.5 text-xs leading-5 text-on-surface-variant">
            <p>
              Batas bawah: HPP {formatRupiah(referenceCost)} × faktor satuan{" "}
              {factor} = {formatRupiah(floor)}
            </p>
            <p className="mt-0.5">
              Perkiraan margin: {estimatedMargin ?? "Masukkan harga bulat positif."}
            </p>
            <p className="mt-0.5">
              Petunjuk ini tidak menggantikan validasi server.
            </p>
          </div>
        ) : null}
        <TextareaField
          label="Alasan perubahan (wajib)"
          value={reason}
          required
          rows={3}
          onChange={(event) => setReason(event.target.value)}
        />
        <div className="flex justify-end gap-3">
          <Button
            type="button"
            variant="outlined"
            disabled={saving}
            onClick={onClose}
          >
            Batal
          </Button>
          <Button type="submit" disabled={saving}>
            {saving ? "Menyimpan..." : "Simpan Harga"}
          </Button>
        </div>
      </form>
    </Modal>
  );
}

export function ProductPricesPanel({
  product,
  units,
  conversions,
  canWrite,
  onGoCost,
}: PricingPanelProps & { onGoCost: () => void }) {
  const [prices, setPrices] = useState<ProductPrice[]>([]);
  const [cost, setCost] = useState<ProductCost | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [showInactive, setShowInactive] = useState(false);
  const [reloadToken, setReloadToken] = useState(0);
  const [editing, setEditing] = useState<ProductPrice | null>(null);
  const [formOpen, setFormOpen] = useState(false);
  const [deactivating, setDeactivating] = useState<ProductPrice | null>(null);
  const [deactivateReason, setDeactivateReason] = useState("");
  const [deactivateError, setDeactivateError] = useState<string | null>(null);
  const [deactivatingBusy, setDeactivatingBusy] = useState(false);
  const [notice, setNotice] = useState<MarginLowWarning | null>(null);
  const [saved, setSaved] = useState(false);
  const [savedMessage, setSavedMessage] = useState("");

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void Promise.all([
      listProductPrices(product.id),
      getProductCost(product.id),
    ])
      .then(([loadedPrices, loadedCost]) => {
        if (!active) return;
        setPrices(loadedPrices);
        setCost(loadedCost);
      })
      .catch((loadError: unknown) => {
        if (active) {
          setError(errorText(loadError, "Gagal memuat harga dan HPP."));
        }
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [product.id, reloadToken]);

  const unitById = useMemo(
    () => new Map(units.map((unit) => [unit.id, unit])),
    [units],
  );
  const availableUnits = useMemo(
    () =>
      units.filter(
        (unit) =>
          unit.is_active &&
          (unit.id === product.base_unit_id ||
            conversions.some((conversion) => conversion.unit_id === unit.id)),
      ),
    [conversions, product.base_unit_id, units],
  );
  const visiblePrices = useMemo(
    () =>
      orderPriceRows(
        prices.filter((price) => showInactive || price.is_active),
      ),
    [prices, showInactive],
  );
  const groupedPrices = useMemo(() => {
    const groups = new Map<string, ProductPrice[]>();
    for (const price of visiblePrices) {
      const group = groups.get(price.unit_id) ?? [];
      group.push(price);
      groups.set(price.unit_id, group);
    }
    return Array.from(groups.entries()).sort((a, b) =>
      unitTitle(unitById.get(a[0])).localeCompare(
        unitTitle(unitById.get(b[0])),
        "id",
      ),
    );
  }, [unitById, visiblePrices]);

  const openNew = () => {
    setEditing(null);
    setFormOpen(true);
  };

  const onPriceSaved = (warnings: MarginLowWarning[]) => {
    setFormOpen(false);
    setNotice(warnings[0] ?? null);
    setSaved(true);
    setSavedMessage("Harga tersimpan.");
    setReloadToken((current) => current + 1);
  };

  const deactivate = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (!deactivating) return;
    setDeactivatingBusy(true);
    setDeactivateError(null);
    try {
      await deactivateProductPrice(deactivating.id, deactivateReason);
      setDeactivating(null);
      setDeactivateReason("");
      setSaved(true);
      setSavedMessage("Harga dinonaktifkan.");
      setReloadToken((current) => current + 1);
    } catch (deactivateFailure) {
      setDeactivateError(
        errorText(deactivateFailure, "Gagal menonaktifkan harga."),
      );
    } finally {
      setDeactivatingBusy(false);
    }
  };

  if (loading) {
    return (
      <div role="status" aria-label="Memuat harga produk" className="space-y-3">
        <Skeleton className="h-14 w-full" />
        <Skeleton className="h-32 w-full" />
        <Skeleton className="h-32 w-full" />
      </div>
    );
  }
  if (error || !cost) {
    return (
      <>
        {saved ? (
          <p role="status" className="mb-4 rounded-sm bg-success-container px-4 py-3 text-sm text-on-success-container">
            {savedMessage}
          </p>
        ) : null}
        <ErrorState
          description={error ?? "Data harga dan HPP tidak tersedia."}
          onRetry={() => setReloadToken((current) => current + 1)}
        />
      </>
    );
  }

  return (
    <section className="space-y-4" aria-labelledby="product-prices-title">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h2 id="product-prices-title" className="text-lg font-semibold text-on-surface">
            Harga Normal per Satuan
          </h2>
          <p className="mt-1 text-sm text-on-surface-variant">
            Harga grosir berlaku berdasarkan jumlah minimum pada satuan yang dipilih.
          </p>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          <Button
            variant="outlined"
            icon={showInactive ? <EyeOff aria-hidden="true" size={17} /> : <Eye aria-hidden="true" size={17} />}
            onClick={() => setShowInactive((current) => !current)}
          >
            {showInactive ? "Sembunyikan nonaktif" : "Tampilkan nonaktif"}
          </Button>
          {canWrite ? (
            <Button
              icon={<Plus aria-hidden="true" size={18} />}
              disabled={!cost?.reference_cost || availableUnits.length === 0}
              onClick={openNew}
            >
              Tambah Harga
            </Button>
          ) : null}
        </div>
      </div>

      {saved ? (
        <p
          role="status"
          className="rounded-sm bg-success-container px-4 py-3 text-sm text-on-success-container"
        >
          {savedMessage}
          <button
            type="button"
            aria-label="Tutup pemberitahuan"
            className="ml-3 min-h-11 px-2 font-semibold underline"
            onClick={() => setSaved(false)}
          >
            Tutup
          </button>
        </p>
      ) : null}
      {notice ? <WarningNotice warning={notice} /> : null}
      {cost?.reference_cost === null ? (
        <div className="flex flex-wrap items-center justify-between gap-3 rounded-md border border-warning/30 bg-warning-container p-4 text-on-warning-container">
          <p className="font-medium">Tetapkan HPP referensi dulu sebelum menambahkan harga.</p>
          <Button variant="outlined" onClick={onGoCost}>
            Buka HPP Referensi
            <ArrowRight aria-hidden="true" size={17} />
          </Button>
        </div>
      ) : null}
      {prices.length === 0 ? (
        <Card>
          <EmptyState
            title="Belum ada harga"
            description={
              product.is_active
                ? "Tambahkan harga normal untuk satuan yang digunakan produk."
                : "Produk nonaktif belum memiliki harga. Produk tetap ditampilkan dan perubahan ditentukan oleh server."
            }
            action={
              canWrite && product.is_active && cost?.reference_cost !== null
                ? <Button onClick={openNew}>Tambah Harga</Button>
                : null
            }
          />
        </Card>
      ) : visiblePrices.length === 0 ? (
        <Card className="p-4 text-sm text-on-surface-variant">
          {showInactive
            ? "Tidak ada harga untuk filter yang dipilih."
            : "Belum ada harga aktif. Nonaktifkan sakelar untuk memeriksa harga lama."}
        </Card>
      ) : (
        groupedPrices.map(([unitId, unitPrices]) => (
          <PriceGroup
            key={unitId}
            prices={unitPrices}
            unit={unitById.get(unitId)}
            product={product}
            conversions={conversions}
            referenceCost={cost?.reference_cost ?? null}
            canWrite={canWrite}
            onEdit={(priceItem) => {
              setEditing(priceItem);
              setFormOpen(true);
            }}
            onDeactivate={(priceItem) => {
              setDeactivating(priceItem);
              setDeactivateReason("");
              setDeactivateError(null);
            }}
          />
        ))
      )}

      <PriceFormDialog
        open={formOpen}
        productId={product.id}
        units={units}
        availableUnits={availableUnits}
        editing={editing}
        product={product}
        conversions={conversions}
        referenceCost={cost.reference_cost ?? "0"}
        onClose={() => setFormOpen(false)}
        onSaved={onPriceSaved}
      />
      <Modal
        open={deactivating !== null}
        onClose={() => {
          if (!deactivatingBusy) setDeactivating(null);
        }}
        title="Nonaktifkan harga?"
        description="Harga ini tidak akan digunakan untuk transaksi baru."
        variant="warning"
      >
        <form onSubmit={deactivate} className="space-y-4">
          <p className="font-semibold text-on-surface">
            {deactivating?.price_type === "NORMAL" ? "Normal" : "Grosir"} ·{" "}
            {unitTitle(unitById.get(deactivating?.unit_id ?? ""))}
          </p>
          {deactivateError ? (
            <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
              {deactivateError}
            </p>
          ) : null}
          <TextareaField
            label="Alasan penonaktifan (wajib)"
            value={deactivateReason}
            required
            onChange={(event) => setDeactivateReason(event.target.value)}
          />
          <div className="flex justify-end gap-3">
            <Button type="button" variant="outlined" disabled={deactivatingBusy} onClick={() => setDeactivating(null)}>
              Batal
            </Button>
            <Button type="submit" variant="danger" disabled={deactivatingBusy}>
              {deactivatingBusy ? "Menyimpan..." : "Ya, nonaktifkan"}
            </Button>
          </div>
        </form>
      </Modal>
    </section>
  );
}

function PriceGroup({
  prices,
  unit,
  product,
  conversions,
  referenceCost,
  canWrite,
  onEdit,
  onDeactivate,
}: {
  prices: ProductPrice[];
  unit: Unit | undefined;
  product: Product;
  conversions: ProductConversion[];
  referenceCost: string | null;
  canWrite: boolean;
  onEdit: (price: ProductPrice) => void;
  onDeactivate: (price: ProductPrice) => void;
}) {
  const factor = factorForUnit(prices[0]?.unit_id ?? "", product, conversions);
  return (
    <Card className="space-y-3 p-4">
      <h3 className="font-semibold text-on-surface">{unitTitle(unit)}</h3>
      <div className="space-y-3 lg:hidden">
        {prices.map((price) => (
          <article key={price.id} className="space-y-3 rounded-sm border border-outline-variant p-3">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <p className="font-semibold">
                {price.price_type === "NORMAL" ? "Normal" : "Grosir"}
                {price.price_type === "WHOLESALE" && price.min_quantity
                  ? ` · min. ${formatQuantity(price.min_quantity, unit?.code)}`
                  : ""}
              </p>
              <StatusBadge kind={price.is_active ? "success" : "neutral"}>
                {price.is_active ? "Aktif" : "Nonaktif"}
              </StatusBadge>
            </div>
            <p className="text-lg font-semibold tabular-nums">{formatRupiah(price.price)}</p>
            {price.is_active &&
            belowCost(price.price, referenceCost, factor) ? (
              <PriceBelowCostBadge />
            ) : null}
            <p className="text-xs text-on-surface-variant">
              Diubah {formatDateTimeWIB(price.updated_at)}
            </p>
            {canWrite ? (
              <div className="flex gap-2">
                <Button variant="outlined" className="flex-1" icon={<Pencil aria-hidden="true" size={16} />} onClick={() => onEdit(price)}>
                  Ubah
                </Button>
                {price.is_active ? (
                  <Button variant="danger" className="flex-1" onClick={() => onDeactivate(price)}>
                    Nonaktifkan
                  </Button>
                ) : null}
              </div>
            ) : null}
          </article>
        ))}
      </div>
      <div className="hidden overflow-x-auto lg:block">
        <table className="w-full border-collapse text-left text-sm">
          <thead className="bg-surface-container-low text-xs text-on-surface-variant">
            <tr>
              <th scope="col" className="px-3 py-3 font-medium">Jenis</th>
              <th scope="col" className="px-3 py-3 font-medium">Min. qty</th>
              <th scope="col" className="px-3 py-3 font-medium">Harga</th>
              <th scope="col" className="px-3 py-3 font-medium">Status</th>
              <th scope="col" className="px-3 py-3 font-medium">Diubah</th>
              {canWrite ? <th scope="col" className="px-3 py-3 text-right font-medium">Aksi</th> : null}
            </tr>
          </thead>
          <tbody className="divide-y divide-outline-variant">
            {prices.map((price) => (
              <tr key={price.id}>
                <td className="px-3 py-3 font-medium">
                  {price.price_type === "NORMAL" ? "Normal" : "Grosir"}
                </td>
                <td className="px-3 py-3 tabular-nums">
                  {price.min_quantity
                    ? formatQuantity(price.min_quantity, unit?.code)
                    : "—"}
                </td>
                <td className="px-3 py-3">
                  <div className="space-y-1">
                    <span className="font-semibold tabular-nums">{formatRupiah(price.price)}</span>
                    {price.is_active &&
                    belowCost(price.price, referenceCost, factor) ? (
                      <div><PriceBelowCostBadge /></div>
                    ) : null}
                  </div>
                </td>
                <td className="px-3 py-3">
                  <StatusBadge kind={price.is_active ? "success" : "neutral"}>
                    {price.is_active ? "Aktif" : "Nonaktif"}
                  </StatusBadge>
                </td>
                <td className="whitespace-nowrap px-3 py-3 text-xs text-on-surface-variant">
                  {formatDateTimeWIB(price.updated_at)}
                </td>
                {canWrite ? (
                  <td className="px-3 py-2">
                    <div className="flex justify-end gap-2">
                      <Button variant="outlined" icon={<Pencil aria-hidden="true" size={16} />} onClick={() => onEdit(price)}>
                        Ubah
                      </Button>
                      {price.is_active ? (
                        <Button variant="danger" onClick={() => onDeactivate(price)}>
                          Nonaktifkan
                        </Button>
                      ) : null}
                    </div>
                  </td>
                ) : null}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </Card>
  );
}

export function ProductCostPanel({
  product,
  units,
  conversions,
  canWrite,
  onGoPrices,
}: PricingPanelProps & { onGoPrices: () => void }) {
  const [cost, setCost] = useState<ProductCost | null>(null);
  const [settings, setSettings] = useState<PricingSettings | null>(null);
  const [names, setNames] = useState<Map<string, string>>(new Map());
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [reloadToken, setReloadToken] = useState(0);
  const [costDialog, setCostDialog] = useState(false);
  const [costValue, setCostValue] = useState("");
  const [costReason, setCostReason] = useState("");
  const [costError, setCostError] = useState<string | null>(null);
  const [savingCost, setSavingCost] = useState(false);
  const [costWarnings, setCostWarnings] = useState<PriceBelowCostWarning[]>([]);
  const [costWarningPrices, setCostWarningPrices] = useState<ProductPrice[]>([]);
  const [warningReadError, setWarningReadError] = useState<string | null>(null);
  const [costSaved, setCostSaved] = useState(false);
  const [marginDialog, setMarginDialog] = useState(false);
  const [marginValue, setMarginValue] = useState("");
  const [marginReason, setMarginReason] = useState("");
  const [marginError, setMarginError] = useState<string | null>(null);
  const [savingMargin, setSavingMargin] = useState(false);
  const [marginSaved, setMarginSaved] = useState(false);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void Promise.all([
      getProductCost(product.id),
      getPricingSettings(),
    ])
      .then(async ([loadedCost, loadedSettings]) => {
        const profileNames = await getProfileNames(
          [loadedCost.updated_by, loadedSettings.updated_by].filter(
            (id): id is string => Boolean(id),
          ),
        );
        if (!active) return;
        setCost(loadedCost);
        setSettings(loadedSettings);
        setNames(profileNames);
      })
      .catch((loadError: unknown) => {
        if (active) setError(errorText(loadError, "Gagal memuat data HPP dan margin."));
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [product.id, reloadToken]);

  const saveCost = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setCostError(null);
    setSavingCost(true);
    try {
      const warnings = await setProductCost({
        productId: product.id,
        referenceCost: costValue,
        reason: costReason,
      });
      setCostWarnings(warnings);
      setCostWarningPrices([]);
      setWarningReadError(null);
      setCost((current) =>
        current ? { ...current, reference_cost: costValue.trim() } : current,
      );
      setCostSaved(true);
      setCostDialog(false);
      setCostReason("");
      void listProductPrices(product.id)
        .then(setCostWarningPrices)
        .catch((warningError: unknown) =>
          setWarningReadError(
            errorText(warningError, "Gagal memuat detail harga yang diperingatkan."),
          ),
        );
      setReloadToken((current) => current + 1);
    } catch (saveError) {
      setCostError(errorText(saveError, "Gagal menyimpan HPP referensi."));
    } finally {
      setSavingCost(false);
    }
  };

  const saveMargin = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setMarginError(null);
    setSavingMargin(true);
    try {
      await setMinimumMargin({
        minMarginPercent: marginValue.trim() === "" ? null : marginValue,
        reason: marginReason,
      });
      setMarginSaved(true);
      setMarginDialog(false);
      setMarginReason("");
      setReloadToken((current) => current + 1);
    } catch (saveError) {
      setMarginError(errorText(saveError, "Gagal menyimpan batas margin."));
    } finally {
      setSavingMargin(false);
    }
  };

  if (loading) {
    return (
      <div role="status" aria-label="Memuat HPP referensi" className="space-y-3">
        <Skeleton className="h-32 w-full" />
        <Skeleton className="h-28 w-full" />
      </div>
    );
  }
  if (error || !cost || !settings) {
    return (
      <>
        {costSaved ? (
          <p role="status" className="mb-4 rounded-sm bg-success-container px-4 py-3 text-sm text-on-success-container">
            HPP referensi tersimpan.
          </p>
        ) : null}
        {marginSaved ? (
          <p role="status" className="mb-4 rounded-sm bg-success-container px-4 py-3 text-sm text-on-success-container">
            Batas margin minimum tersimpan.
          </p>
        ) : null}
        <ErrorState
          description={error ?? "Data HPP dan batas margin tidak tersedia."}
          onRetry={() => setReloadToken((current) => current + 1)}
        />
      </>
    );
  }

  const author = (id: string | null) => (id ? names.get(id) ?? "Pengguna" : "Pengguna");
  return (
    <section className="space-y-4" aria-labelledby="product-cost-title">
      <div className="grid gap-4 lg:grid-cols-2">
        <Card className="space-y-4 p-5">
          <div className="flex flex-wrap items-start justify-between gap-3">
            <div>
              <h2 id="product-cost-title" className="text-lg font-semibold text-on-surface">
                HPP Referensi Saat Ini
              </h2>
              <p className="mt-1 text-sm text-on-surface-variant">
                Per satuan dasar: {units.find((unit) => unit.id === product.base_unit_id)?.name ?? "—"}
              </p>
            </div>
            {canWrite ? (
              <Button onClick={() => {
                setCostValue(cost.reference_cost ?? "");
                setCostReason("");
                setCostError(null);
                setCostDialog(true);
              }}>
                Ubah HPP
              </Button>
            ) : <StatusBadge kind="neutral">Hanya baca</StatusBadge>}
          </div>
          <p className="text-2xl font-semibold tabular-nums text-on-surface">
            {cost.reference_cost === null ? "Belum ditetapkan" : formatRupiah(cost.reference_cost)}
          </p>
          <p className="text-sm leading-6 text-on-surface-variant">
            HPP referensi hanya digunakan untuk validasi margin dan peringatan harga, bukan HPP transaksi. HPP transaksi dihitung dari batch FIFO.
          </p>
          {cost.updated_at ? (
            <p className="text-xs text-on-surface-variant">
              Terakhir diubah {formatDateTimeWIB(cost.updated_at)} oleh {author(cost.updated_by)}
            </p>
          ) : null}
        </Card>

        <Card className="space-y-4 p-5">
          <div className="flex flex-wrap items-start justify-between gap-3">
            <div>
              <h2 className="text-lg font-semibold text-on-surface">
                Batas Margin Minimum
              </h2>
              <p className="mt-1 text-sm text-on-surface-variant">
                Berlaku global untuk semua produk, bukan hanya produk ini.
              </p>
            </div>
            {canWrite ? (
              <Button
                variant="outlined"
                onClick={() => {
                  setMarginValue(settings.min_margin_percent ?? "");
                  setMarginReason("");
                  setMarginError(null);
                  setMarginDialog(true);
                }}
              >
                Ubah Batas
              </Button>
            ) : null}
          </div>
          <p className="text-2xl font-semibold tabular-nums text-on-surface">
            {settings.min_margin_percent === null
              ? "Tidak diatur"
              : formatPercent(settings.min_margin_percent)}
          </p>
          {settings.updated_at ? (
            <p className="text-xs text-on-surface-variant">
              Terakhir diubah {formatDateTimeWIB(settings.updated_at)}
              {settings.updated_by ? ` oleh ${author(settings.updated_by)}` : ""}
            </p>
          ) : null}
        </Card>
      </div>

      {costSaved ? (
        <p role="status" className="rounded-sm bg-success-container px-4 py-3 text-sm text-on-success-container">
          HPP referensi tersimpan.
        </p>
      ) : null}
      {marginSaved ? (
        <p role="status" className="rounded-sm bg-success-container px-4 py-3 text-sm text-on-success-container">
          Batas margin minimum tersimpan.
        </p>
      ) : null}
      {costWarnings.length ? (
        <div className="space-y-3 rounded-md border border-warning/30 bg-warning-container p-4 text-on-warning-container">
          <div className="flex items-start gap-3">
            <AlertTriangle aria-hidden="true" className="mt-0.5 shrink-0" size={20} />
            <div>
              <h3 className="font-semibold">Harga di bawah modal setelah HPP diperbarui</h3>
              <p className="mt-1 text-sm">HPP sudah tersimpan. Periksa harga berikut dan sesuaikan bila diperlukan.</p>
            </div>
          </div>
          {warningReadError ? (
            <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
              {warningReadError}
            </p>
          ) : null}
          <ul className="space-y-2">
            {costWarnings.map((warning) => {
              const unit = units.find((item) => item.id === warning.unit_id);
              const factor = factorForUnit(warning.unit_id, product, conversions);
              const savedPrice = costWarningPrices.find(
                (priceItem) => priceItem.id === warning.price_id,
              );
              const warningPrice =
                savedPrice?.price ?? warning.price ?? null;
              const quantity =
                savedPrice?.min_quantity ?? warning.min_quantity ?? null;
              const floor = factor && cost.reference_cost !== null
                ? floorRupiah(cost.reference_cost, factor)
                : warning.floor_price
                  ? ceilDecimalToRupiah(warning.floor_price)
                  : null;
              return (
                <li key={`${warning.price_id}:${warning.price_source ?? ""}`} className="rounded-sm bg-surface-container-lowest/60 p-3 text-sm">
                  {warning.price_source === "CUSTOMER" ? "Harga khusus pelanggan" : warning.price_type ?? "Harga"}
                  {" · "}{unitTitle(unit)}
                  {quantity
                    ? ` · min. ${formatQuantity(quantity, unit?.code)}`
                    : ""}
                  {" · "}{warningPrice ? formatRupiah(warningPrice) : "Nominal tidak tersedia"}
                  {floor !== null ? ` · batas bawah ${formatRupiah(floor)}` : ""}
                </li>
              );
            })}
          </ul>
          <Button variant="outlined" onClick={onGoPrices}>
            Buka tab Harga
            <ArrowRight aria-hidden="true" size={17} />
          </Button>
        </div>
      ) : null}

      <Modal
        open={costDialog}
        onClose={() => { if (!savingCost) setCostDialog(false); }}
        title="Ubah HPP Referensi"
        description="Masukkan HPP per satuan dasar dan alasan perubahan."
      >
        <form onSubmit={saveCost} className="space-y-4">
          {costError ? <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">{costError}</p> : null}
          <TextField
            label="HPP Referensi Baru (Rp)"
            value={costValue}
            required
            inputMode="numeric"
            pattern="[0-9]+"
            helperText="Rupiah bulat, nol atau lebih."
            onChange={(event) => setCostValue(event.target.value)}
          />
          <TextareaField label="Alasan perubahan (wajib)" value={costReason} required onChange={(event) => setCostReason(event.target.value)} />
          <div className="flex justify-end gap-3">
            <Button type="button" variant="outlined" disabled={savingCost} onClick={() => setCostDialog(false)}>Batal</Button>
            <Button type="submit" disabled={savingCost}>{savingCost ? "Menyimpan..." : "Simpan HPP"}</Button>
          </div>
        </form>
      </Modal>
      <Modal
        open={marginDialog}
        onClose={() => { if (!savingMargin) setMarginDialog(false); }}
        title="Ubah Batas Margin Minimum"
        description="Pengaturan ini berlaku global untuk semua produk. Kosongkan untuk mematikan batas."
      >
        <form onSubmit={saveMargin} className="space-y-4">
          {marginError ? <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">{marginError}</p> : null}
          <TextField
            label="Batas margin (%)"
            value={marginValue}
            inputMode="decimal"
            min="0"
            max="100"
            step="0.01"
            helperText="Kosongkan untuk tidak menetapkan batas."
            onChange={(event) => setMarginValue(event.target.value)}
          />
          <TextareaField label="Alasan perubahan (wajib)" value={marginReason} required onChange={(event) => setMarginReason(event.target.value)} />
          <div className="flex justify-end gap-3">
            <Button type="button" variant="outlined" disabled={savingMargin} onClick={() => setMarginDialog(false)}>Batal</Button>
            <Button type="submit" disabled={savingMargin}>{savingMargin ? "Menyimpan..." : "Simpan Batas"}</Button>
          </div>
        </form>
      </Modal>
    </section>
  );
}

export function ProductPriceHistoryPanel({
  product,
  units,
}: PricingPanelProps) {
  const [items, setItems] = useState<PriceHistory[]>([]);
  const [names, setNames] = useState<Map<string, string>>(new Map());
  const [hasMore, setHasMore] = useState(false);
  const [loading, setLoading] = useState(true);
  const [loadingMore, setLoadingMore] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const unitById = useMemo(
    () => new Map(units.map((unit) => [unit.id, unit])),
    [units],
  );

  const loadPage = async (
    cursor: Pick<PriceHistory, "changed_at" | "id"> | null,
  ) => {
    const page = await listPriceHistory({ productId: product.id, cursor });
    const profileNames = await getProfileNames(
      page.items.map((item) => item.changed_by),
    );
    setNames((current) => new Map([...current, ...profileNames]));
    setItems((current) =>
      cursor ? [...current, ...page.items] : page.items,
    );
    setHasMore(page.hasMore);
  };

  const reload = () => {
    setLoading(true);
    setError(null);
    void loadPage(null)
      .catch((loadError: unknown) =>
        setError(errorText(loadError, "Gagal memuat riwayat harga.")),
      )
      .finally(() => setLoading(false));
  };

  useEffect(() => {
    setItems([]);
    reload();
  }, [product.id]);

  const loadMore = async () => {
    const last = items[items.length - 1];
    if (!last || !hasMore || loadingMore) return;
    setLoadingMore(true);
    setError(null);
    try {
      await loadPage({ changed_at: last.changed_at, id: last.id });
    } catch (loadError) {
      setError(errorText(loadError, "Gagal memuat riwayat harga."));
    } finally {
      setLoadingMore(false);
    }
  };

  if (loading) {
    return (
      <div role="status" aria-label="Memuat riwayat harga" className="space-y-3">
        <Skeleton className="h-16 w-full" />
        <Skeleton className="h-28 w-full" />
        <Skeleton className="h-28 w-full" />
      </div>
    );
  }
  if (error && !items.length) {
    return <ErrorState description={error} onRetry={reload} />;
  }

  return (
    <section className="space-y-4" aria-labelledby="price-history-title">
      <div>
        <h2 id="price-history-title" className="text-lg font-semibold text-on-surface">Riwayat Harga</h2>
        <p className="mt-1 text-sm text-on-surface-variant">
            Catatan perubahan bersifat append-only. Penonaktifan dan penyimpanan ulang harga yang sama dapat memiliki nilai lama dan baru identik; alasan ditampilkan tanpa menebak jenis aksi. HPP referensi tidak memiliki riwayat khusus di tahap ini.
        </p>
      </div>
      {error ? <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">{error}</p> : null}
      {!items.length ? (
        <Card>
          <EmptyState
            title="Belum ada riwayat harga"
            description="Perubahan harga akan muncul di sini setelah tersimpan."
          />
        </Card>
      ) : (
        <>
          <div className="space-y-3 lg:hidden">
            {items.map((item) => (
              <HistoryCard
                key={item.id}
                item={item}
                unit={unitById.get(item.unit_id)}
                actor={names.get(item.changed_by) ?? "Pengguna"}
              />
            ))}
          </div>
          <Card className="hidden overflow-x-auto p-0 lg:block">
            <table className="w-full border-collapse text-left text-sm">
              <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                <tr>
                  <th scope="col" className="px-3 py-3 font-medium">Waktu</th>
                  <th scope="col" className="px-3 py-3 font-medium">Jenis</th>
                  <th scope="col" className="px-3 py-3 font-medium">Satuan</th>
                  <th scope="col" className="px-3 py-3 font-medium">Min. qty</th>
                  <th scope="col" className="px-3 py-3 font-medium">Harga lama → baru</th>
                  <th scope="col" className="px-3 py-3 font-medium">Alasan</th>
                  <th scope="col" className="px-3 py-3 font-medium">Pengubah</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-outline-variant">
                {items.map((item) => (
                  <tr key={item.id}>
                    <td className="whitespace-nowrap px-3 py-3 text-xs">{formatDateTimeWIB(item.changed_at)}</td>
                    <td className="px-3 py-3">{item.price_type === "NORMAL" ? "Normal" : "Grosir"}</td>
                    <td className="px-3 py-3">{unitTitle(unitById.get(item.unit_id))}</td>
                    <td className="px-3 py-3 tabular-nums">{item.min_quantity ? formatQuantity(item.min_quantity, unitById.get(item.unit_id)?.code) : "—"}</td>
                    <td className="whitespace-nowrap px-3 py-3 tabular-nums">
                      {item.old_price === null ? "Baru" : formatRupiah(item.old_price)}
                      {" → "}{formatRupiah(item.new_price)}
                    </td>
                    <td className="max-w-64 px-3 py-3">{item.reason}</td>
                    <td className="px-3 py-3">{names.get(item.changed_by) ?? "Pengguna"}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </Card>
          {hasMore ? (
            <div className="flex justify-center">
              <Button variant="outlined" disabled={loadingMore} onClick={() => void loadMore()}>
                {loadingMore ? "Memuat..." : "Muat lebih banyak"}
              </Button>
            </div>
          ) : null}
        </>
      )}
    </section>
  );
}

function HistoryCard({
  item,
  unit,
  actor,
}: {
  item: PriceHistory;
  unit: Unit | undefined;
  actor: string;
}) {
  return (
    <Card className="space-y-3 p-4">
      <div className="flex items-start justify-between gap-3">
        <div>
          <p className="font-semibold">{item.price_type === "NORMAL" ? "Harga Normal" : "Harga Grosir"}</p>
          <p className="mt-1 text-sm text-on-surface-variant">{unitTitle(unit)}</p>
        </div>
        <span className="text-right text-xs text-on-surface-variant">{formatDateTimeWIB(item.changed_at)}</span>
      </div>
      {item.min_quantity ? (
        <p className="text-sm">Min. qty: {formatQuantity(item.min_quantity, unit?.code)}</p>
      ) : null}
      <p className="font-semibold tabular-nums">
        {item.old_price === null ? "Baru" : formatRupiah(item.old_price)}
        {" → "}{formatRupiah(item.new_price)}
      </p>
      <p className="text-sm leading-5">{item.reason}</p>
      <p className="text-xs text-on-surface-variant">Pengubah: {actor}</p>
    </Card>
  );
}
