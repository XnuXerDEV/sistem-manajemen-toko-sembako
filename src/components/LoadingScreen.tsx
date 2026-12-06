interface LoadingScreenProps {
  label?: string;
}

export function LoadingScreen({ label = "Memuat..." }: LoadingScreenProps) {
  return (
    <div
      className="flex min-h-[50vh] items-center justify-center gap-3 text-sm text-on-surface-variant"
      role="status"
      aria-live="polite"
    >
      <span
        className="size-2 animate-pulse rounded-full bg-primary"
        aria-hidden="true"
      />
      <span>{label}</span>
    </div>
  );
}
