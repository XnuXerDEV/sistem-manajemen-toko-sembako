import { Delete } from "lucide-react";

interface PinPadProps {
  value: string;
  onChange: (value: string) => void;
  length?: number;
  disabled?: boolean;
  label?: string;
  /** Test id untuk wadah papan; membantu tes memastikan PIN tak ada di DOM. */
  id?: string;
}

const KEYS = ["1", "2", "3", "4", "5", "6", "7", "8", "9"];

/**
 * Papan angka PIN 6 digit: digit ditampilkan sebagai titik, tanpa input teks
 * biasa. Nilai PIN hanya berada di state pemanggil (memori) dan dibersihkan
 * pemanggil setelah dikirim.
 */
export function PinPad({
  value,
  onChange,
  length = 6,
  disabled = false,
  label = "PIN 6 digit",
  id,
}: PinPadProps) {
  const append = (digit: string) => {
    if (disabled || value.length >= length) return;
    onChange(value + digit);
  };
  const remove = () => {
    if (disabled) return;
    onChange(value.slice(0, -1));
  };

  return (
    <div
      id={id}
      role="group"
      aria-label={label}
      className="flex flex-col items-center gap-4"
    >
      <div
        aria-label={`${value.length} dari ${length} digit terisi`}
        className="flex gap-2"
      >
        {Array.from({ length }, (_, index) => (
          <span
            key={index}
            aria-hidden="true"
            className={`inline-flex size-10 items-center justify-center rounded-sm border text-lg font-semibold ${
              index < value.length
                ? "border-primary bg-primary text-on-primary"
                : "border-outline-variant bg-surface-container-lowest text-on-surface-variant"
            }`}
          >
            {index < value.length ? "●" : "○"}
          </span>
        ))}
      </div>
      <div className="grid w-full max-w-xs grid-cols-3 gap-2">
        {KEYS.map((digit) => (
          <button
            key={digit}
            type="button"
            disabled={disabled}
            aria-label={`Angka ${digit}`}
            onClick={() => append(digit)}
            className="min-h-11 rounded-sm border border-outline-variant bg-surface-container-lowest text-lg font-semibold text-on-surface hover:bg-surface-container-low disabled:cursor-not-allowed disabled:opacity-50"
          >
            {digit}
          </button>
        ))}
        <button
          type="button"
          disabled={disabled || value.length === 0}
          aria-label="Hapus angka terakhir"
          onClick={remove}
          className="inline-flex min-h-11 items-center justify-center rounded-sm border border-outline-variant bg-surface-container-low text-on-surface hover:bg-surface-container-low disabled:cursor-not-allowed disabled:opacity-50"
        >
          <Delete aria-hidden="true" size={18} />
        </button>
        <button
          type="button"
          disabled={disabled}
          aria-label="Angka 0"
          onClick={() => append("0")}
          className="min-h-11 rounded-sm border border-outline-variant bg-surface-container-lowest text-lg font-semibold text-on-surface hover:bg-surface-container-low disabled:cursor-not-allowed disabled:opacity-50"
        >
          0
        </button>
        <span aria-hidden="true" />
      </div>
    </div>
  );
}
