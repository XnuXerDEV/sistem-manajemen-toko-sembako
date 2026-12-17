import { useEffect, useState } from "react";
import { Link } from "react-router-dom";
import { Card } from "./ui/Card";
import { receivableCustomerGet } from "../services/receivableService";
import { formatRupiah } from "../utils/formatters";

/**
 * Baris ringkas piutang pelanggan untuk halaman detail pelanggan.
 * Dimuat terpisah (lazy) dan gagal memuat tidak boleh merusak halaman.
 */
export function CustomerReceivableLink({ customerId }: { customerId: string }) {
  const [outstanding, setOutstanding] = useState<string | null>(null);

  useEffect(() => {
    let active = true;
    void receivableCustomerGet(customerId)
      .then((data) => {
        if (active && BigInt(data.outstanding) > 0n) {
          setOutstanding(data.outstanding);
        }
      })
      .catch(() => {
        // Galat piutang tidak boleh mengganggu halaman detail pelanggan.
      });
    return () => {
      active = false;
    };
  }, [customerId]);

  if (outstanding === null) return null;
  return (
    <Card className="border-warning/40 bg-warning-container/40 p-2">
      <Link
        to={`/piutang/${customerId}`}
        className="flex min-h-11 flex-wrap items-center justify-between gap-2 rounded-sm px-2 text-sm font-semibold text-on-surface"
      >
        <span>Piutang {formatRupiah(outstanding)} — Lihat</span>
        <span aria-hidden="true" className="underline">
          Lihat Piutang
        </span>
      </Link>
    </Card>
  );
}
