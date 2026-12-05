import { useState, useEffect, useCallback, useRef } from "react";
import { supabase } from "../lib/supabase";

/**
 * Service status koneksi backend.
 * Memantau ketersediaan server secara berkala dan menyediakan
 * fungsi pengecekan aktif.
 */

export type ConnectionStatus = "online" | "offline" | "server-error";

export async function probeBackend(): Promise<ConnectionStatus> {
  const controller = new AbortController();
  let timeoutId: ReturnType<typeof setTimeout> | undefined;

  const timeoutPromise = new Promise<ConnectionStatus>((resolve) => {
    timeoutId = setTimeout(() => {
      controller.abort();
      resolve("offline");
    }, 8000);
  });

  const probePromise = (async (): Promise<ConnectionStatus> => {
    try {
      const { error, status } = await supabase
        .from("roles")
        .select("id")
        .limit(1)
        .abortSignal(controller.signal);

      if (status === 0) {
        return "offline";
      }

      if (error) {
        return status >= 500 ? "server-error" : "online";
      }

      return "online";
    } catch {
      return "offline";
    }
  })();

  const result = await Promise.race([probePromise, timeoutPromise]);
  if (timeoutId !== undefined) {
    clearTimeout(timeoutId);
  }
  return result;
}

export async function ensureOnline(): Promise<boolean> {
  const result = await probeBackend();
  return result === "online";
}

export function useConnectionStatus(intervalMs: number = 300000) {
  const [status, setStatus] = useState<ConnectionStatus>("online");
  const statusRef = useRef<ConnectionStatus>("online");
  const checkingRef = useRef<boolean>(false);

  const checkConnection = useCallback(async (): Promise<boolean> => {
    if (checkingRef.current) {
      return statusRef.current === "online";
    }

    checkingRef.current = true;
    try {
      const nextStatus = await probeBackend();
      statusRef.current = nextStatus;
      setStatus(nextStatus);
      return nextStatus === "online";
    } finally {
      checkingRef.current = false;
    }
  }, []);

  useEffect(() => {
    void checkConnection();

    const intervalId = window.setInterval(() => {
      void checkConnection();
    }, intervalMs);

    const handlePointerDown = () => {
      void checkConnection();
    };

    window.addEventListener("pointerdown", handlePointerDown);

    return () => {
      window.clearInterval(intervalId);
      window.removeEventListener("pointerdown", handlePointerDown);
    };
  }, [checkConnection, intervalMs]);

  return { status, checkConnection };
}

