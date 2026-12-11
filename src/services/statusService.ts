import { useState, useEffect, useCallback, useRef } from "react";
import { supabase } from "../lib/supabase";

/**
 * Service status koneksi backend.
 * Memantau ketersediaan server secara berkala dan menyediakan
 * fungsi pengecekan aktif.
 */

export type ConnectionStatus = "online" | "offline" | "server-error";
const BACKEND_TIMEOUT_MS = 4000;
const FAILED_PROBE_RETRY_MS = 1000;
const EVENT_CHECK_MIN_INTERVAL_MS = 15000;

export async function probeBackend(): Promise<ConnectionStatus> {
  if (typeof navigator !== "undefined" && !navigator.onLine) {
    return "offline";
  }

  const controller = new AbortController();
  let timeoutId: ReturnType<typeof setTimeout> | undefined;

  const timeoutPromise = new Promise<ConnectionStatus>((resolve) => {
    timeoutId = setTimeout(() => {
      controller.abort();
      resolve("offline");
    }, BACKEND_TIMEOUT_MS);
  });

  const probePromise = (async (): Promise<ConnectionStatus> => {
    try {
      const { error, status } = await supabase
        .from("roles")
        .select("id")
        .limit(1)
        .retry(false)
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
  const pendingCheckRef = useRef(false);
  const consecutiveFailuresRef = useRef(0);
  const retryTimeoutRef = useRef<number | undefined>(undefined);
  const lastEventCheckAtRef = useRef(Number.NEGATIVE_INFINITY);
  const checkConnectionRef = useRef<() => Promise<boolean>>(
    async () => true,
  );

  const checkConnection = useCallback(async (): Promise<boolean> => {
    if (checkingRef.current) {
      pendingCheckRef.current = true;
      return statusRef.current === "online";
    }

    if (retryTimeoutRef.current !== undefined) {
      window.clearTimeout(retryTimeoutRef.current);
      retryTimeoutRef.current = undefined;
    }

    checkingRef.current = true;
    try {
      const nextStatus = await probeBackend();
      if (nextStatus === "online") {
        consecutiveFailuresRef.current = 0;
        statusRef.current = "online";
        setStatus("online");
        return true;
      }

      consecutiveFailuresRef.current += 1;
      if (consecutiveFailuresRef.current >= 2) {
        statusRef.current = nextStatus;
        setStatus(nextStatus);
        return false;
      }

      retryTimeoutRef.current = window.setTimeout(() => {
        retryTimeoutRef.current = undefined;
        void checkConnectionRef.current();
      }, FAILED_PROBE_RETRY_MS);
      return statusRef.current === "online";
    } finally {
      checkingRef.current = false;
      if (pendingCheckRef.current) {
        pendingCheckRef.current = false;
        if (retryTimeoutRef.current === undefined) {
          void checkConnectionRef.current();
        }
      }
    }
  }, []);
  checkConnectionRef.current = checkConnection;

  useEffect(() => {
    void checkConnection();

    const intervalId = window.setInterval(() => {
      void checkConnection();
    }, intervalMs);

    const handleConnectionEvent = (bypassLimit = false) => {
      if (bypassLimit) {
        lastEventCheckAtRef.current = Date.now();
        void checkConnection();
        return;
      }

      const now = Date.now();
      if (now - lastEventCheckAtRef.current < EVENT_CHECK_MIN_INTERVAL_MS) {
        return;
      }
      lastEventCheckAtRef.current = now;
      void checkConnection();
    };
    const handleVisibilityChange = () => {
      if (document.visibilityState === "visible") {
        handleConnectionEvent(statusRef.current !== "online");
      }
    };

    const handleOnline = () =>
      handleConnectionEvent(statusRef.current !== "online");
    const handleOffline = () => handleConnectionEvent();

    window.addEventListener("online", handleOnline);
    window.addEventListener("offline", handleOffline);
    document.addEventListener("visibilitychange", handleVisibilityChange);

    return () => {
      window.clearInterval(intervalId);
      if (retryTimeoutRef.current !== undefined) {
        window.clearTimeout(retryTimeoutRef.current);
      }
      window.removeEventListener("online", handleOnline);
      window.removeEventListener("offline", handleOffline);
      document.removeEventListener("visibilitychange", handleVisibilityChange);
    };
  }, [checkConnection, intervalMs]);

  return { status, checkConnection };
}

