import { Search } from "lucide-react";
import { useId } from "react";
import type { ChangeEvent } from "react";

interface SearchBarProps {
  value: string;
  onChange: (value: string) => void;
  label: string;
  placeholder?: string;
  className?: string;
}

export function SearchBar({
  value,
  onChange,
  label,
  placeholder,
  className = "",
}: SearchBarProps) {
  const id = useId();
  return (
    <div className={`relative ${className}`}>
      <label htmlFor={id} className="sr-only">
        {label}
      </label>
      <Search
        aria-hidden="true"
        size={18}
        className="pointer-events-none absolute left-3 top-1/2 -translate-y-1/2 text-on-surface-variant"
      />
      <input
        id={id}
        type="search"
        value={value}
        placeholder={placeholder}
        onChange={(event: ChangeEvent<HTMLInputElement>) =>
          onChange(event.currentTarget.value)
        }
        className="min-h-11 w-full rounded-sm border border-outline-variant bg-surface-container-lowest pl-10 pr-3 text-on-surface placeholder:text-on-surface-variant"
      />
    </div>
  );
}
