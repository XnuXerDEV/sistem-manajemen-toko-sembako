import type {
  Product,
  ProductConversion,
  Unit,
} from "../services/productService";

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

export function decimalToScaled(value: string, places: number): bigint {
  const plain = expandDecimalNotation(value.trim());
  const match = /^(\d+)(?:\.(\d*))?$/.exec(plain);
  if (!match) throw new RangeError("Format angka desimal tidak valid.");
  const fraction = match[2] ?? "";
  if (fraction.length > places) {
    throw new RangeError("Angka desimal melebihi presisi yang didukung.");
  }
  return BigInt(`${match[1]}${fraction.padEnd(places, "0")}`);
}

export function ceilDecimalToRupiah(value: string): string {
  const match = /^(\d+)(?:\.(\d*))?$/.exec(expandDecimalNotation(value.trim()));
  if (!match) throw new RangeError("Format batas HPP tidak valid.");
  const whole = BigInt(match[1]);
  const fraction = match[2] ?? "";
  return String(whole + (/[^0]/.test(fraction) ? 1n : 0n));
}

export function formatPercent(value: string): string {
  const parsed = Number(value);
  if (!Number.isFinite(parsed)) {
    throw new RangeError("Format persentase tidak valid.");
  }
  return `${new Intl.NumberFormat("id-ID", {
    maximumFractionDigits: 2,
  }).format(parsed)}%`;
}

export function factorForUnit(
  unitId: string,
  product: Product,
  conversions: ProductConversion[],
): string | null {
  if (unitId === product.base_unit_id) return "1";
  const conversion = conversions.find((item) => item.unit_id === unitId);
  return conversion ? String(conversion.factor_to_base) : null;
}

export function belowCost(
  price: string,
  referenceCost: string | null,
  factor: string | null,
): boolean {
  if (referenceCost === null || factor === null) return false;
  const unitFactor = decimalToScaled(factor, 8);
  // Skala desimal eksak menghindari pembulatan lencana; server tetap penentu.
  return BigInt(price) * 100_000_000n < BigInt(referenceCost) * unitFactor;
}

export function floorRupiah(referenceCost: string, factor: string): string {
  const scaled = BigInt(referenceCost) * decimalToScaled(factor, 8);
  const divisor = 100_000_000n;
  return String((scaled + divisor - 1n) / divisor);
}

export function estimatedMarginPercent(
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

export function unitTitle(unit: Unit | undefined): string {
  return unit ? `${unit.name} (${unit.code})` : "Satuan tidak ditemukan";
}
