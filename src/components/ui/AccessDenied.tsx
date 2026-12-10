import { LockKeyhole } from "lucide-react";
import { useNavigate } from "react-router-dom";
import { Button } from "./Button";

interface AccessDeniedProps {
  description?: string;
  onBack?: () => void;
}

export function AccessDenied({
  description,
  onBack,
}: AccessDeniedProps) {
  const navigate = useNavigate();
  return (
    <section className="mx-auto flex max-w-xl flex-col items-center gap-4 py-12 text-center">
      <span className="inline-flex size-14 items-center justify-center rounded-full bg-warning-container text-on-warning-container">
        <LockKeyhole aria-hidden="true" size={26} />
      </span>
      <h1 className="text-2xl font-semibold text-on-surface">
        Anda tidak memiliki akses ke data ini.
      </h1>
      {description ? (
        <p className="max-w-lg text-sm leading-6 text-on-surface-variant">
          {description}
        </p>
      ) : null}
      <Button variant="tonal" onClick={onBack ?? (() => navigate("/"))}>
        Kembali
      </Button>
    </section>
  );
}
