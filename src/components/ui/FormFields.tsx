import { useId, type InputHTMLAttributes, type SelectHTMLAttributes, type TextareaHTMLAttributes } from "react";

interface FieldLabels {
  label: string;
  helperText?: string;
  error?: string;
  id?: string;
  className?: string;
}

type TextFieldProps = FieldLabels & InputHTMLAttributes<HTMLInputElement>;
type SelectFieldProps = FieldLabels & SelectHTMLAttributes<HTMLSelectElement>;
type TextareaFieldProps = FieldLabels & TextareaHTMLAttributes<HTMLTextAreaElement>;

const controlClass =
  "min-h-11 w-full rounded-sm border border-outline-variant bg-surface-container-lowest px-3 text-on-surface placeholder:text-on-surface-variant disabled:cursor-not-allowed disabled:bg-surface-container-low";

function FieldSupport({
  id,
  helperText,
  error,
}: {
  id: string;
  helperText?: string;
  error?: string;
}) {
  const message = error ?? helperText;
  if (!message) return null;
  return (
    <p
      id={`${id}-support`}
      className={`text-sm ${error ? "text-error" : "text-on-surface-variant"}`}
    >
      {message}
    </p>
  );
}

export function TextField({
  label,
  helperText,
  error,
  id: idProp,
  className = "",
  ...props
}: TextFieldProps) {
  const generatedId = useId();
  const id = idProp ?? generatedId;
  const describedBy =
    [props["aria-describedby"], helperText || error ? `${id}-support` : null]
      .filter(Boolean)
      .join(" ") || undefined;
  return (
    <div className={`flex flex-col gap-1 ${className}`}>
      <label htmlFor={id} className="text-sm font-semibold text-on-surface">
        {label}
      </label>
      <input
        {...props}
        id={id}
        aria-invalid={error ? true : props["aria-invalid"]}
        aria-describedby={describedBy}
        className={`${controlClass} ${error ? "border-error" : ""}`}
      />
      <FieldSupport id={id} helperText={helperText} error={error} />
    </div>
  );
}

export function SelectField({
  label,
  helperText,
  error,
  id: idProp,
  className = "",
  children,
  ...props
}: SelectFieldProps) {
  const generatedId = useId();
  const id = idProp ?? generatedId;
  const describedBy =
    [props["aria-describedby"], helperText || error ? `${id}-support` : null]
      .filter(Boolean)
      .join(" ") || undefined;
  return (
    <div className={`flex flex-col gap-1 ${className}`}>
      <label htmlFor={id} className="text-sm font-semibold text-on-surface">
        {label}
      </label>
      <select
        {...props}
        id={id}
        aria-invalid={error ? true : props["aria-invalid"]}
        aria-describedby={describedBy}
        className={`${controlClass} ${error ? "border-error" : ""}`}
      >
        {children}
      </select>
      <FieldSupport id={id} helperText={helperText} error={error} />
    </div>
  );
}

export function TextareaField({
  label,
  helperText,
  error,
  id: idProp,
  className = "",
  rows = 3,
  ...props
}: TextareaFieldProps) {
  const generatedId = useId();
  const id = idProp ?? generatedId;
  const describedBy =
    [props["aria-describedby"], helperText || error ? `${id}-support` : null]
      .filter(Boolean)
      .join(" ") || undefined;
  return (
    <div className={`flex flex-col gap-1 ${className}`}>
      <label htmlFor={id} className="text-sm font-semibold text-on-surface">
        {label}
      </label>
      <textarea
        {...props}
        id={id}
        rows={rows}
        aria-invalid={error ? true : props["aria-invalid"]}
        aria-describedby={describedBy}
        className={`${controlClass} min-h-24 py-2 ${error ? "border-error" : ""}`}
      />
      <FieldSupport id={id} helperText={helperText} error={error} />
    </div>
  );
}
