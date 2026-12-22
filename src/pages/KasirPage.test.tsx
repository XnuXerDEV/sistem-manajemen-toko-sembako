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
  releaseCashierSession,
  CashierSessionError,
} from "../services/cashierService";
import { useAuth } from "../auth/useAuth";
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

vi.mock("../auth/useAuth", () => ({ useAuth: vi.fn() }));

const mockedValidate = vi.mocked(validateCashierSession);
const mockedOpen = vi.mocked(openCashierSession);
const mockedRelease = vi.mocked(releaseCashierSession);
const mockedUseAuth = vi.mocked(useAuth);
const mockedUseConnectionIndicator = vi.mocked(useConnectionIndicator);

function setRole(role: "OWNER" | "ADMIN" | "CASHIER") {
  mockedUseAuth.mockReturnValue({
    status: "authenticated",
    user: {
      id: "u-1",
      email: "u@example.test",
      fullName: "Pengguna",
      role,
    },
    unauthenticatedReason: null,
    login: vi.fn().mockResolvedValue(undefined),
    logout: vi.fn().mockResolvedValue(undefined),
  });
}

beforeEach(() => {
  vi.clearAllMocks();
  setRole("CASHIER");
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
  it.each(["OWNER", "ADMIN"] as const)(
    "%s langsung melihat POS tanpa memanggil RPC sesi kasir perangkat",
    async (role) => {
      setRole(role);
      mockedValidate.mockResolvedValue({
        session_id: "cs-9",
        epoch: 3,
        status: "ACTIVE",
        started_at: "2026-12-05T00:00:00Z",
        expires_at: "2026-12-06T00:00:00Z",
      });

      renderWithSession({ sessionId: "cs-lama", epoch: 1 });

      expect(await screen.findByTestId("pos-page")).toBeInTheDocument();
      expect(mockedValidate).not.toHaveBeenCalled();
      expect(mockedOpen).not.toHaveBeenCalled();
      expect(mockedRelease).not.toHaveBeenCalled();
      expect(mockedUseConnectionIndicator).toBeDefined();
      expect(screen.queryByText("Buka sesi kasir")).not.toBeInTheDocument();
      expect(screen.queryByText("Sesi kasir aktif")).not.toBeInTheDocument();
      expect(screen.queryByText(/ID sesi:/)).not.toBeInTheDocument();
      expect(screen.queryByRole("button", { name: "Tutup Sesi" })).not.toBeInTheDocument();
      expect(screen.getByText("Sesi konteks: KOSONG")).toBeInTheDocument();
    },
  );

  it("KASIR tetap memvalidasi sesi perangkat sebelum menampilkan POS", async () => {
    mockedValidate.mockResolvedValue({
      session_id: "cs-9",
      epoch: 3,
      status: "ACTIVE",
      started_at: "2026-12-05T00:00:00Z",
      expires_at: "2026-12-06T00:00:00Z",
    });

    renderWithSession();

    expect(await screen.findByTestId("pos-page")).toBeInTheDocument();
    expect(mockedValidate).toHaveBeenCalledTimes(1);
    expect(screen.getByText("Sesi konteks: cs-9:3")).toBeInTheDocument();
    expect(screen.getByText("Sesi kasir aktif")).toBeInTheDocument();
  });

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
