import { forwardRef, type ButtonHTMLAttributes, type ReactNode } from "react";

type ButtonVariant = "primary" | "tonal" | "outlined" | "danger" | "icon";

interface ButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  variant?: ButtonVariant;
  icon?: ReactNode;
  iconOnly?: boolean;
}

const variants: Record<ButtonVariant, string> = {
  primary: "bg-primary text-on-primary hover:bg-primary-container",
  tonal:
    "bg-secondary-container text-on-secondary-container hover:bg-surface-container-high",
  outlined:
    "border border-outline-variant bg-surface-container-lowest text-on-surface hover:bg-surface-container-low",
  danger: "bg-error text-on-error hover:opacity-90",
  icon:
    "bg-transparent text-on-surface-variant hover:bg-surface-container",
};

export const Button = forwardRef<HTMLButtonElement, ButtonProps>(
  function Button(
    {
      variant = "primary",
      icon,
      iconOnly = false,
      className = "",
      children,
      type = "button",
      ...props
    },
    ref,
  ) {
    return (
      <button
        ref={ref}
        type={type}
        className={[
          "inline-flex min-h-11 items-center justify-center gap-2 rounded-sm px-4 font-semibold transition-colors duration-100 disabled:cursor-not-allowed disabled:opacity-50",
          variants[variant],
          iconOnly ? "w-11 px-0" : "",
          className,
        ]
          .filter(Boolean)
          .join(" ")}
        {...props}
      >
        {icon}
        {!iconOnly && children}
      </button>
    );
  },
);
