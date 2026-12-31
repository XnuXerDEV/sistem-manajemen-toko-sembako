import { useEffect, useState } from "react";
import { todayWibIso } from "../utils/dates";

export { todayWibIso };

export const ACCOUNT_TYPE_LABELS: Record<string, string> = {
  ASSET: "Aset",
  LIABILITY: "Kewajiban",
  EQUITY: "Modal",
  REVENUE: "Pendapatan",
  CONTRA_REVENUE: "Pengurang Pendapatan",
  COGS: "HPP",
  EXPENSE: "Beban",
};

export function accountTypeLabel(value: string): string {
  return ACCOUNT_TYPE_LABELS[value] ?? value;
}

export const SOURCE_TYPE_LABELS: Record<string, string> = {
  MANUAL: "Manual",
  REVERSAL: "Pembalikan",
  SALE: "Penjualan",
  SALE_RETURN: "Retur Penjualan",
  SALE_VOID: "Pembatalan Penjualan",
  PURCHASE: "Pembelian",
  SUPPLIER_PAYMENT: "Bayar Supplier",
  PURCHASE_RETURN: "Retur Pembelian",
  RECEIVABLE_PAYMENT: "Bayar Piutang",
  CASH: "Kas",
  STOCK_LOSS: "Kerugian Stok",
  EXPENSE: "Beban",
  CAPITAL: "Modal",
  DRAWING: "Prive",
  PAYROLL: "Gaji",
};

export const SOURCE_TYPE_OPTIONS = Object.keys(SOURCE_TYPE_LABELS);

export function sourceTypeLabel(value: string): string {
  return SOURCE_TYPE_LABELS[value] ?? value;
}

export function normalBalanceLabel(value: string): string {
  if (value === "DEBIT") return "Debit";
  if (value === "CREDIT") return "Kredit";
  return value;
}

/** Tanggal 1 bulan berjalan (WIB) untuk default filter. */
export function monthStartIso(todayIso: string = todayWibIso()): string {
  const match = /^(\d{4})-(\d{2})-\d{2}$/.exec(todayIso);
  return match ? `${match[1]}-${match[2]}-01` : todayIso;
}

/** Debounce nilai input/filter ±300 ms tanpa meng-unmount kontrol. */
export function useDebouncedValue<T>(value: T, delay = 300): T {
  const [debounced, setDebounced] = useState(value);
  useEffect(() => {
    const timer = window.setTimeout(() => setDebounced(value), delay);
    return () => window.clearTimeout(timer);
  }, [value, delay]);
  return debounced;
}

/** Apakah nominal BigInt Rupiah bernilai nol. */
export function isZeroMoney(value: string): boolean {
  try {
    return BigInt(value) === 0n;
  } catch {
    return false;
  }
}
