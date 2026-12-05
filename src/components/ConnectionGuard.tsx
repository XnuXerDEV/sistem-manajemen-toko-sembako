import React from "react";
import { useConnectionStatus } from "../services/statusService";

/**
 * ConnectionGuard: Layar penghalang (overlay) yang muncul saat koneksi
 * ke backend terputus. Mencegah interaksi UI sesuai PRD v0.4.
 */

export function ConnectionGuard({ children }: { children: React.ReactNode }) {
  const { status, checkConnection } = useConnectionStatus(300000); // 5 menit

  if (status === "offline") {
    return (
      <div className="relative">
        {/* Overlay Penghalang */}
        <div className="fixed inset-0 z-[9999] flex items-center justify-center bg-black/60 backdrop-blur-sm">
          <div className="max-w-md rounded-lg bg-white p-8 text-center shadow-2xl">
            <div className="mb-4 text-red-600">
              <svg xmlns="http://www.w3.org/2000/svg" className="mx-auto h-16 w-16" fill="none" viewBox="0 0 24 24" stroke="currentColor">
                <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={2} d="M18.364 5.636l-3.536 3.536m0 5.656l3.536 3.536M9.172 9.172L5.636 5.636m3.536 9.192l-3.536 3.536M21 12a9 9 0 11-18 0 9 9 0 0118 0zm-5 0a4 4 0 11-8 0 4 4 0 018 0z" />
              </svg>
            </div>
            <h2 className="mb-2 text-xl font-bold text-gray-900">Koneksi Terputus</h2>
            <p className="mb-6 text-gray-600">
              Sistem tidak dapat menghubungi server. Pastikan Anda memiliki koneksi internet dan coba hubungkan kembali.
            </p>
            <button
              onClick={() => void checkConnection()}
              className="w-full rounded-md bg-blue-600 px-4 py-2 font-semibold text-white transition-colors hover:bg-blue-700"
            >
              Coba Hubungkan Kembali
            </button>
          </div>
        </div>

        {/* Content tetap dirender di bawah overlay tapi tidak bisa diinteraksi */}
        <div className="pointer-events-none opacity-50 grayscale">
          {children}
        </div>
      </div>
    );
  }

  return <>{children}</>;
}
