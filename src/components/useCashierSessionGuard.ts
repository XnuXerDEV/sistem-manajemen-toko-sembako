import { useCallback } from "react";
import { useNavigate } from "react-router-dom";
import { useCashierSession } from "./CashierSessionContext";

function sessionErrorCode(cause: unknown): string | undefined {
  if (cause && typeof cause === "object") {
    const code = (cause as { code?: unknown }).code;
    if (typeof code === "string") return code;
  }
  return undefined;
}

/**
 * Menangani SES02/SES03 dari RPC kas/piutang: sesi kasir perangkat sudah
 * tidak berlaku, jadi kosongkan sesi lokal (memori) lalu arahkan ke /kasir.
 * Mengembalikan true bila galat sudah ditangani pemanggil.
 */
export function useCashierSessionGuard(): (cause: unknown) => boolean {
  const { setActive } = useCashierSession();
  const navigate = useNavigate();

  return useCallback(
    (cause: unknown) => {
      const code = sessionErrorCode(cause);
      if (code === "SES02" || code === "SES03") {
        setActive(null);
        navigate("/kasir", { replace: true });
        return true;
      }
      return false;
    },
    [navigate, setActive],
  );
}
