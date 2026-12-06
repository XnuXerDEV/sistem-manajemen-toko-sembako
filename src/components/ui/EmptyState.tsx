import type { ReactNode } from "react";

interface EmptyStateProps {
  title: string;
  description: string;
  icon?: ReactNode;
  action?: ReactNode;
}

export function EmptyState({
  title,
  description,
  icon,
  action,
}: EmptyStateProps) {
  return (
    <section className="flex flex-col items-center gap-3 py-10 text-center">
      {icon ? (
        <span className="mb-1 inline-flex size-12 items-center justify-center rounded-full bg-surface-container text-on-surface-variant">
          {icon}
        </span>
      ) : null}
      <h2 className="text-lg font-semibold text-on-surface">{title}</h2>
      <p className="max-w-md text-sm leading-6 text-on-surface-variant">
        {description}
      </p>
      {action}
    </section>
  );
}
