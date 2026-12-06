import type { HTMLAttributes } from "react";

export function Card({
  className = "",
  ...props
}: HTMLAttributes<HTMLElement>) {
  return (
    <section
      className={`rounded-md border border-outline-variant bg-surface-container-lowest p-5 ${className}`}
      {...props}
    />
  );
}
