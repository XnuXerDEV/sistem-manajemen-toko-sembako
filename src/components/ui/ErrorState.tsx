import { AlertCircle } from "lucide-react";
import { Button } from "./Button";

interface ErrorStateProps {
  title?: string;
  description: string;
  onRetry: () => void;
  retryLabel?: string;
}

export function ErrorState({
  title = "Gagal memuat data",
  description,
  onRetry,
  retryLabel = "Muat Ulang Data",
}: ErrorStateProps) {
  return (
    <section
      role="alert"
      className="flex flex-col items-center gap-3 py-10 text-center"
    >
      <AlertCircle aria-hidden="true" className="text-error" size={28} />
      <h2 className="text-lg font-semibold text-on-surface">{title}</h2>
      <p className="max-w-md text-sm leading-6 text-on-surface-variant">
        {description}
      </p>
      <Button onClick={onRetry}>{retryLabel}</Button>
    </section>
  );
}
