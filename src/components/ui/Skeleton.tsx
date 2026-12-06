interface SkeletonProps {
  className?: string;
  lines?: number;
}

export function Skeleton({ className = "", lines = 1 }: SkeletonProps) {
  return (
    <div
      aria-hidden="true"
      className={`flex animate-pulse flex-col gap-3 ${className}`}
    >
      {Array.from({ length: lines }, (_, index) => (
        <span
          key={index}
          className={`block h-4 rounded-sm bg-surface-container-high ${index === lines - 1 && lines > 1 ? "w-3/4" : "w-full"}`}
        />
      ))}
    </div>
  );
}
