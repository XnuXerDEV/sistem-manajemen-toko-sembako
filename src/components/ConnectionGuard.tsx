import { useEffect, useRef, useState } from "react";
import type { ReactNode } from "react";
import { CloudOff } from "lucide-react";
import { useConnectionStatus } from "../services/statusService";
import { ConnectionIndicatorContext } from "./connectionContext";
import { Button } from "./ui/Button";

export function ConnectionGuard({ children }: { children: ReactNode }) {
  const { status, checkConnection } = useConnectionStatus(300000);
  const [browserOnline, setBrowserOnline] = useState(
    () => typeof navigator === "undefined" || navigator.onLine,
  );
  const retryButtonRef = useRef<HTMLButtonElement>(null);
  const disconnected = status !== "online";

  useEffect(() => {
    const updateBrowserStatus = () => setBrowserOnline(navigator.onLine);
    window.addEventListener("online", updateBrowserStatus);
    window.addEventListener("offline", updateBrowserStatus);
    return () => {
      window.removeEventListener("online", updateBrowserStatus);
      window.removeEventListener("offline", updateBrowserStatus);
    };
  }, []);

  useEffect(() => {
    if (disconnected) retryButtonRef.current?.focus();
  }, [disconnected]);

  return (
    <ConnectionIndicatorContext.Provider
      value={{ browserOnline, status, checkConnection }}
    >
      <div
        aria-hidden={disconnected ? true : undefined}
        inert={disconnected ? true : undefined}
      >
        {children}
      </div>
      {disconnected ? (
        <div
          role="alertdialog"
          aria-modal="true"
          aria-labelledby="connection-error-title"
          className="fixed inset-0 z-[100] flex items-center justify-center bg-on-surface/25 p-4"
        >
          <section className="flex w-full max-w-sm flex-col items-center gap-5 rounded-lg border border-outline-variant bg-surface-container-lowest p-6 text-center shadow-modal">
            <span className="inline-flex size-14 items-center justify-center rounded-full bg-surface-container-high text-on-surface-variant">
              <CloudOff aria-hidden="true" size={28} />
            </span>
            <div className="flex flex-col gap-2">
              <h1
                id="connection-error-title"
                className="text-xl font-semibold text-on-surface"
              >
                Sistem sedang tidak dapat digunakan.
              </h1>
              <p className="text-sm leading-6 text-on-surface-variant">
                Periksa koneksi internet.
              </p>
            </div>
            <Button
              ref={retryButtonRef}
              onClick={() => void checkConnection()}
              className="w-full"
            >
              Coba Lagi
            </Button>
          </section>
        </div>
      ) : null}
    </ConnectionIndicatorContext.Provider>
  );
}
