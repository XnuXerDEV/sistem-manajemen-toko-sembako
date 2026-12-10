import { render, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { KasirPage } from "./KasirPage";
import {
  validateCashierSession,
  openCashierSession,
  CashierSessionError,
} from "../services/cashierService";
import { useConnectionIndicator } from "../components/connectionContext";

vi.mock("../services/cashierService", () => ({
  CashierSessionError: class CashierSessionError extends Error {
    info: { kind: string; message: string };
    code?: string;
    constructor(
      info: { kind: string; message: string },
      code?: string,
    ) {
      super(info.message);
      this.info = info;
      this.code = code;
    }
  },
  validateCashierSession: vi.fn(),
  openCashierSession: vi.fn(),
  releaseCashierSession: vi.fn(),
}));

vi.mock("../components/connectionContext", () => ({
  useConnectionIndicator: vi.fn(),
}));

const mockedValidate = vi.mocked(validateCashierSession);
const mockedOpen = vi.mocked(openCashierSession);
const mockedUseConnectionIndicator = vi.mocked(useConnectionIndicator);

beforeEach(() => {
  vi.clearAllMocks();
  mockedUseConnectionIndicator.mockReturnValue({
    browserOnline: true,
    status: "online",
    checkConnection: vi.fn().mockResolvedValue(true),
  });
});

describe("KasirPage", () => {
  it("tidak menampilkan klaim berhasil disimpan", async () => {
    mockedValidate.mockRejectedValue(
      new CashierSessionError({
        kind: "cashier-session-expired",
        message: "Sesi kasir telah kedaluwarsa.",
      }),
    );

    render(<KasirPage />);

    expect(
      await screen.findByText("Buka sesi kasir"),
    ).toBeInTheDocument();
    expect(screen.queryByText(/berhasil disimpan/i)).not.toBeInTheDocument();
  });

  it("menonaktifkan tombol sesi saat offline", async () => {
    mockedUseConnectionIndicator.mockReturnValue({
      browserOnline: false,
      status: "offline",
      checkConnection: vi.fn().mockResolvedValue(false),
    });
    mockedValidate.mockResolvedValue({
      session_id: "session-1",
      epoch: 1,
      status: "ACTIVE",
      started_at: "2026-12-05T00:00:00Z",
      expires_at: "2026-12-06T00:00:00Z",
    });

    render(<KasirPage />);

    expect(
      await screen.findByRole("button", { name: "Tutup Sesi" }),
    ).toBeDisabled();
  });

  it("menonaktifkan tombol buka saat offline", async () => {
    mockedUseConnectionIndicator.mockReturnValue({
      browserOnline: false,
      status: "offline",
      checkConnection: vi.fn().mockResolvedValue(false),
    });
    mockedValidate.mockRejectedValue(
      new CashierSessionError({
        kind: "cashier-session-conflict",
        message: "Tidak ada sesi.",
      }),
    );

    render(<KasirPage />);

    expect(
      await screen.findByRole("button", { name: "Buka Sesi Sekarang" }),
    ).toBeDisabled();
  });

  it("menampilkan kartu konflik khusus saat open ditolak SES04", async () => {
    mockedValidate.mockRejectedValue(
      new CashierSessionError({
        kind: "cashier-session-conflict",
        message: "Tidak ada sesi kasir aktif untuk pengguna ini.",
      }),
    );
    mockedOpen.mockRejectedValue(
      new CashierSessionError(
        {
          kind: "cashier-session-conflict",
          message: "Sudah ada sesi kasir aktif milik pengguna lain.",
        },
        "SES04",
      ),
    );

    render(<KasirPage />);
    await screen.findByRole("button", { name: "Buka Sesi Sekarang" });
    screen.getByRole("button", { name: "Buka Sesi Sekarang" }).click();

    expect(
      await screen.findByRole("heading", { name: "Konflik Sesi Kasir" }),
    ).toBeInTheDocument();
    expect(
      screen.getByText(
        "Sesi kasir sedang aktif di perangkat lain. Pemilik atau admin harus melakukan Force Takeover sebelum Anda membuka sesi baru.",
      ),
    ).toBeInTheDocument();
    expect(screen.queryByText("Gagal membuka sesi kasir.")).not.toBeInTheDocument();
  });
});
