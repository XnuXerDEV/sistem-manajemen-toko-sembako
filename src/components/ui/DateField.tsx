import { useEffect, useId, useRef, useState } from "react";
import { Calendar } from "lucide-react";
import { displayDateToIso, isoToDisplayDate, maskDateInput } from "../../utils/dates";

interface DateFieldProps {
  label: string;
  /** Nilai ISO YYYY-MM-DD, atau "" bila kosong. */
  value: string;
  /** Mengeluarkan ISO YYYY-MM-DD, atau "" bila kosong/tidak valid. */
  onChange: (iso: string) => void;
  helperText?: string;
  error?: string;
  id?: string;
  className?: string;
  required?: boolean;
  disabled?: boolean;
  /** Batas ISO YYYY-MM-DD (inklusif). */
  min?: string;
  max?: string;
}

const controlClass =
  "min-h-11 w-full rounded-sm border border-outline-variant bg-surface-container-lowest px-3 text-on-surface placeholder:text-on-surface-variant disabled:cursor-not-allowed disabled:bg-surface-container-low";

/**
 * Kolom tanggal tampil DD-MM-YYYY (nilai keluar tetap ISO YYYY-MM-DD).
 * Tombol kalender membuka pemilih tanggal native lewat input tersembunyi;
 * pemilih native boleh berformat browser, kolom utama selalu DD-MM-YYYY.
 */
export function DateField({
  label,
  value,
  onChange,
  helperText,
  error,
  id: idProp,
  className = "",
  required = false,
  disabled = false,
  min,
  max,
}: DateFieldProps) {
  const generatedId = useId();
  const id = idProp ?? generatedId;
  const [display, setDisplay] = useState(() => isoToDisplayDate(value));
  const [touched, setTouched] = useState(false);
  const lastEmittedRef = useRef<string>(value);
  const nativeRef = useRef<HTMLInputElement>(null);

  // Sinkron dari luar hanya bila nilai berubah bukan akibat ketikan sendiri.
  useEffect(() => {
    if (value !== lastEmittedRef.current) {
      lastEmittedRef.current = value;
      setDisplay(isoToDisplayDate(value));
    }
  }, [value]);

  const iso = displayDateToIso(display);
  let internalError: string | null = null;
  if (touched) {
    if (display.trim() === "") {
      if (required) internalError = "Tanggal wajib diisi.";
    } else if (iso === null) {
      internalError = "Tanggal tidak valid. Gunakan format DD-MM-YYYY.";
    } else if (max && iso > max) {
      internalError = "Tanggal tidak boleh di masa depan.";
    } else if (min && iso < min) {
      internalError = "Tanggal tidak boleh sudah lewat.";
    }
  }
  const shownError = error ?? internalError;
  const supportId = `${id}-support`;
  const describedBy = [helperText || shownError ? supportId : null]
    .filter(Boolean)
    .join(" ") || undefined;

  const emit = (nextDisplay: string) => {
    setDisplay(nextDisplay);
    const nextIso = displayDateToIso(nextDisplay) ?? "";
    lastEmittedRef.current = nextIso;
    onChange(nextIso);
  };

  const openNativePicker = () => {
    const input = nativeRef.current;
    if (!input) return;
    const picker = input as HTMLInputElement & {
      showPicker?: () => void;
    };
    if (typeof picker.showPicker === "function") {
      try {
        picker.showPicker();
        return;
      } catch {
        // Lanjut ke fallback klik di bawah.
      }
    }
    input.focus();
    input.click();
  };

  return (
    <div className={`flex flex-col gap-1 ${className}`}>
      <label htmlFor={id} className="text-sm font-semibold text-on-surface">
        {label}
      </label>
      <div className="relative">
        <input
          id={id}
          type="text"
          inputMode="numeric"
          autoComplete="off"
          placeholder="DD-MM-YYYY"
          maxLength={10}
          value={display}
          disabled={disabled}
          required={required}
          aria-invalid={shownError ? true : undefined}
          aria-describedby={describedBy}
          onChange={(event) => emit(maskDateInput(event.target.value))}
          onBlur={() => setTouched(true)}
          className={`${controlClass} pr-12 ${shownError ? "border-error" : ""}`}
        />
        <button
          type="button"
          aria-label="Pilih tanggal"
          disabled={disabled}
          onClick={openNativePicker}
          className="absolute top-0 right-0 inline-flex size-11 items-center justify-center rounded-sm text-on-surface-variant hover:bg-surface-container-low disabled:cursor-not-allowed disabled:opacity-50"
        >
          <Calendar aria-hidden="true" size={18} />
        </button>
        <input
          ref={nativeRef}
          type="date"
          tabIndex={-1}
          aria-hidden="true"
          disabled={disabled}
          value={iso ?? value}
          min={min}
          max={max}
          onChange={(event) => {
            const nextIso = event.target.value;
            setTouched(true);
            if (nextIso) {
              emit(isoToDisplayDate(nextIso));
            }
          }}
          className="sr-only"
        />
      </div>
      {shownError || helperText ? (
        <p
          id={supportId}
          className={`text-sm ${shownError ? "text-error" : "text-on-surface-variant"}`}
        >
          {shownError ?? helperText}
        </p>
      ) : null}
    </div>
  );
}
