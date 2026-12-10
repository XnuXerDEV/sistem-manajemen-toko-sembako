const rupiahFormatter = new Intl.NumberFormat("id-ID", {
  style: "currency",
  currency: "IDR",
  maximumFractionDigits: 0,
});

function parseIntegerAmount(value: number | string): bigint {
  if (typeof value === "number") {
    if (!Number.isSafeInteger(value)) {
      throw new RangeError("Nilai Rupiah harus bilangan bulat yang aman.");
    }
    return BigInt(value);
  }

  if (!/^[+-]?\d+$/.test(value.trim())) {
    throw new TypeError("Nilai Rupiah harus berupa bilangan bulat.");
  }
  return BigInt(value.trim());
}

export function formatRupiah(value: number | string): string {
  return rupiahFormatter.format(parseIntegerAmount(value)).replace(/\s/g, "");
}

function expandDecimal(value: string): { negative: boolean; integer: string; fraction: string } {
  const match = /^([+-]?)(\d+)(?:\.(\d*))?(?:e([+-]?\d+))?$/i.exec(value.trim());
  if (!match) {
    throw new TypeError("Kuantitas harus berupa angka.");
  }

  const negative = match[1] === "-";
  const digits = `${match[2]}${match[3] ?? ""}`;
  const decimalPosition = match[2].length + Number(match[4] ?? 0);

  let integer: string;
  let fraction: string;
  if (decimalPosition <= 0) {
    integer = "0";
    fraction = `${"0".repeat(-decimalPosition)}${digits}`;
  } else if (decimalPosition >= digits.length) {
    integer = `${digits}${"0".repeat(decimalPosition - digits.length)}`;
    fraction = "";
  } else {
    integer = digits.slice(0, decimalPosition);
    fraction = digits.slice(decimalPosition);
  }

  integer = integer.replace(/^0+(?=\d)/, "");
  fraction = fraction.replace(/0+$/, "");
  return { negative: negative && !/^0+$/.test(`${integer}${fraction}`), integer, fraction };
}

export function formatQuantity(value: number | string, unit?: string): string {
  if (typeof value === "number" && !Number.isFinite(value)) {
    throw new TypeError("Kuantitas harus berupa angka yang terbatas.");
  }

  const { negative, integer, fraction } = expandDecimal(String(value));
  const groupedInteger = integer.replace(/\B(?=(\d{3})+(?!\d))/g, ".");
  const formatted = `${negative ? "-" : ""}${groupedInteger}${fraction ? `,${fraction}` : ""}`;
  return unit?.trim() ? `${formatted} ${unit.trim()}` : formatted;
}

export function formatDateTimeWIB(value: string | Date): string {
  const date = value instanceof Date ? new Date(value.getTime()) : new Date(value);
  if (Number.isNaN(date.getTime())) {
    throw new RangeError("Tanggal tidak valid.");
  }

  const parts = new Intl.DateTimeFormat("en-GB", {
    timeZone: "Asia/Jakarta",
    day: "2-digit",
    month: "2-digit",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  }).formatToParts(date);
  const values = Object.fromEntries(parts.map(({ type, value: part }) => [type, part]));
  return `${values.day}-${values.month}-${values.year}, ${values.hour}:${values.minute} WIB`;
}
