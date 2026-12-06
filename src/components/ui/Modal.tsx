import { useEffect, useId, useRef, type ReactNode } from "react";
import { X } from "lucide-react";
import { Button } from "./Button";

type ModalVariant = "standard" | "warning" | "drawer";

interface ModalProps {
  open: boolean;
  onClose: () => void;
  title: string;
  description?: string;
  variant?: ModalVariant;
  children: ReactNode;
}

const FOCUSABLE = [
  "a[href]",
  "button:not([disabled])",
  "input:not([disabled])",
  "select:not([disabled])",
  "textarea:not([disabled])",
  "[tabindex]:not([tabindex='-1'])",
].join(",");

export function Modal({
  open,
  onClose,
  title,
  description,
  variant = "standard",
  children,
}: ModalProps) {
  const dialogRef = useRef<HTMLDivElement>(null);
  const onCloseRef = useRef(onClose);
  const id = useId();
  onCloseRef.current = onClose;

  useEffect(() => {
    if (!open || !dialogRef.current) return;

    const dialog = dialogRef.current;
    const previousFocus = document.activeElement as HTMLElement | null;
    const focusable = () =>
      Array.from(dialog.querySelectorAll<HTMLElement>(FOCUSABLE));
    (focusable()[0] ?? dialog).focus();

    const handleKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        event.preventDefault();
        onCloseRef.current();
        return;
      }

      if (event.key !== "Tab") return;
      const elements = focusable();
      if (elements.length === 0) {
        event.preventDefault();
        dialog.focus();
        return;
      }

      const first = elements[0];
      const last = elements[elements.length - 1];
      if (event.shiftKey && document.activeElement === first) {
        event.preventDefault();
        last.focus();
      } else if (!event.shiftKey && document.activeElement === last) {
        event.preventDefault();
        first.focus();
      }
    };

    document.addEventListener("keydown", handleKeyDown);
    return () => {
      document.removeEventListener("keydown", handleKeyDown);
      previousFocus?.focus();
    };
  }, [open]);

  if (!open) return null;

  return (
    <div
      className={`fixed inset-0 z-50 flex bg-on-surface/40 p-4 ${variant === "drawer" ? "justify-start p-0" : "items-center justify-center"}`}
      onMouseDown={(event) => {
        if (event.target === event.currentTarget) onClose();
      }}
    >
      <div
        ref={dialogRef}
        role="dialog"
        aria-modal="true"
        aria-labelledby={`${id}-title`}
        aria-describedby={description ? `${id}-description` : undefined}
        tabIndex={-1}
        className={[
          "relative w-full border border-outline-variant bg-surface-container-lowest p-6 outline-none shadow-modal",
          variant === "drawer"
            ? "min-h-full max-w-sm overflow-y-auto rounded-r-md"
            : "max-w-lg rounded-lg",
          variant === "warning" ? "border-error/40" : "",
        ]
          .filter(Boolean)
          .join(" ")}
      >
        <div className="mb-5 flex items-start justify-between gap-4">
          <div>
            <h2
              id={`${id}-title`}
              className="text-xl font-semibold text-on-surface"
            >
              {title}
            </h2>
            {description ? (
              <p
                id={`${id}-description`}
                className="mt-2 text-sm leading-6 text-on-surface-variant"
              >
                {description}
              </p>
            ) : null}
          </div>
          <Button
            variant="icon"
            icon={<X aria-hidden="true" size={20} />}
            iconOnly
            aria-label="Tutup dialog"
            onClick={onClose}
          />
        </div>
        {children}
      </div>
    </div>
  );
}
