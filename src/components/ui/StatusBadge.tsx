import type { ReactNode } from "react";

export type StatusBadgeKind = "success" | "warning" | "error" | "neutral";

interface StatusBadgeProps {
  kind: StatusBadgeKind;
  children: ReactNode;
  className?: string;
}

const styles: Record<StatusBadgeKind, string> = {
  success: "bg-success-container text-on-success-container",
  warning: "bg-warning-container text-on-warning-container",
  error: "bg-error-container text-on-error-container",
  neutral: "bg-surface-container-high text-on-surface-variant",
};

export function StatusBadge({
  kind,
  children,
  className = "",
}: StatusBadgeProps) {
  return (
    <span
      role="status"
      className={`inline-flex min-h-8 items-center gap-2 rounded-full px-3 text-xs font-semibold ${styles[kind]} ${className}`}
    >
      <span className="size-2 rounded-full bg-current" aria-hidden="true" />
      {children}
    </span>
  );
}
