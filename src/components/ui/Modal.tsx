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
          "relative w-full border border-outline-variant bg-surface-container-lowest outline-none shadow-modal",
          variant === "drawer"
            ? "h-[100dvh] max-h-[100dvh] min-h-0 max-w-sm overflow-y-auto overscroll-contain rounded-r-md p-4 sm:p-6"
            : "max-h-[calc(100dvh-2rem)] max-w-lg overflow-y-auto overscroll-contain rounded-lg p-4 sm:p-6",
          variant === "warning" ? "border-error/40" : "",
        ]
          .filter(Boolean)
          .join(" ")}
      >
        <div className="mb-4 flex items-start justify-between gap-4 sm:mb-5">
          <div>
            <h2
              id={`${id}-title`}
              className="text-lg font-semibold text-on-surface sm:text-xl"
            >
              {title}
            </h2>
            {description ? (
              <p
                id={`${id}-description`}
                className="mt-1 text-sm leading-5 text-on-surface-variant sm:mt-2 sm:leading-6"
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
