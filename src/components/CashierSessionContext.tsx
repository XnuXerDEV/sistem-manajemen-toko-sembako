import {
  createContext,
  useCallback,
  useContext,
  useMemo,
  useState,
  type ReactNode,
} from "react";

export interface ActiveCashierSession {
  sessionId: string;
  epoch: number | string;
}

interface CashierSessionContextValue {
  active: ActiveCashierSession | null;
  setActive: (session: ActiveCashierSession | null) => void;
}

/**
 * Sesi kasir aktif perangkat untuk keperluan RPC Tahap 7 (kas & piutang).
 * Disimpan HANYA di memori React — tidak di localStorage/sessionStorage —
 * sesuai aturan tanpa rahasia/sesi bisnis di penyimpanan browser.
 * Nilai default no-op agar halaman yang dirender terpisah di tes tetap aman.
 */
const CashierSessionContext = createContext<CashierSessionContextValue>({
  active: null,
  setActive: () => undefined,
});

export function CashierSessionProvider({
  children,
  initialSession = null,
}: {
  children: ReactNode;
  initialSession?: ActiveCashierSession | null;
}) {
  const [active, setActiveState] = useState<ActiveCashierSession | null>(
    initialSession,
  );
  const setActive = useCallback(
    (session: ActiveCashierSession | null) => setActiveState(session),
    [],
  );
  const value = useMemo(() => ({ active, setActive }), [active, setActive]);
  return (
    <CashierSessionContext.Provider value={value}>
      {children}
    </CashierSessionContext.Provider>
  );
}

export function useCashierSession(): CashierSessionContextValue {
  return useContext(CashierSessionContext);
}
