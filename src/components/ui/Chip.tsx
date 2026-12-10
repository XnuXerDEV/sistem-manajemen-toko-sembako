import type { ButtonHTMLAttributes, ReactNode } from "react";
import { X } from "lucide-react";

interface FilterChipProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  variant?: "filter";
  selected?: boolean;
  children: ReactNode;
}

interface InputChipProps {
  variant: "input";
  children: ReactNode;
  onRemove: () => void;
  removeLabel: string;
  className?: string;
}

type ChipProps = FilterChipProps | InputChipProps;

export function Chip(props: ChipProps) {
  if (props.variant === "input") {
    return (
      <span
        className={`inline-flex min-h-11 items-center gap-2 rounded-full bg-secondary-container px-3 text-sm text-on-secondary-container ${props.className ?? ""}`}
      >
        {props.children}
        <button
          type="button"
          aria-label={props.removeLabel}
          onClick={props.onRemove}
          className="inline-flex size-11 items-center justify-center rounded-full hover:bg-surface-container-high"
        >
          <X aria-hidden="true" size={16} />
        </button>
      </span>
    );
  }

  const { selected = false, className = "", children, ...buttonProps } = props;
  return (
    <button
      type="button"
      aria-pressed={selected}
      className={[
        "inline-flex min-h-11 items-center justify-center rounded-full border px-4 text-sm font-medium transition-colors duration-100",
        selected
          ? "border-primary bg-primary text-on-primary"
          : "border-outline-variant bg-surface-container-lowest text-on-surface-variant hover:bg-surface-container-low",
        className,
      ]
        .filter(Boolean)
        .join(" ")}
      {...buttonProps}
    >
      {children}
    </button>
  );
}
