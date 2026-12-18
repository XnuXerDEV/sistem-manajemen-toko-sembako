import { render, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter } from "react-router-dom";
import { KasirPage } from "./KasirPage";
import {
  CashierSessionProvider,
  useCashierSession,
} from "../components/CashierSessionContext";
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

vi.mock("./PosPage", () => ({
  PosPage: () => <div data-testid="pos-page" />,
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

function SessionProbe() {
  const { active } = useCashierSession();
  return (
    <div>
      Sesi konteks: {active ? `${active.sessionId}:${active.epoch}` : "KOSONG"}
    </div>
  );
}

function renderWithSession(initialSession: {
  sessionId: string;
  epoch: number;
} | null = null) {
  return render(
    <MemoryRouter>
      <CashierSessionProvider initialSession={initialSession}>
        <KasirPage />
        <SessionProbe />
      </CashierSessionProvider>
    </MemoryRouter>,
  );
}

describe("KasirPage", () => {
  it("mempublikasikan sesi aktif ke konteks", async () => {
    mockedValidate.mockResolvedValue({
      session_id: "cs-9",
      epoch: 3,
      status: "ACTIVE",
      started_at: "2026-12-05T00:00:00Z",
      expires_at: "2026-12-06T00:00:00Z",
    });

    renderWithSession();

    expect(await screen.findByText("Sesi konteks: cs-9:3")).toBeInTheDocument();
  });

  it("mengosongkan sesi konteks saat validasi gagal", async () => {
    mockedValidate.mockRejectedValue(
      new CashierSessionError({
        kind: "cashier-session-conflict",
        message: "Tidak ada sesi kasir aktif untuk pengguna ini.",
      }),
    );

    renderWithSession({ sessionId: "cs-lama", epoch: 1 });

    expect(
      await screen.findByText("Sesi konteks: KOSONG"),
    ).toBeInTheDocument();
  });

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
