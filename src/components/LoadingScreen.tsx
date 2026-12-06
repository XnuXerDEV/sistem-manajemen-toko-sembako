interface LoadingScreenProps {
  label?: string;
}

export function LoadingScreen({ label = "Memuat..." }: LoadingScreenProps) {
  return (
    <div className="loading-screen" role="status" aria-live="polite">
      <span className="loading-dot" aria-hidden="true" />
      <span>{label}</span>
    </div>
  );
}
