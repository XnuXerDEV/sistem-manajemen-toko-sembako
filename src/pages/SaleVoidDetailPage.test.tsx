import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import {
  CashierSessionProvider,
  type ActiveCashierSession,
} from "../components/CashierSessionContext";
import { SaleVoidDetailPage } from "./SaleVoidDetailPage";
import type { SaleVoidDetail } from "../services/saleReturnService";

const mocks = vi.hoisted(() => {
  class SaleReturnServiceError extends Error {
    code?: string;
    details?: Record<string, unknown>;
    constructor(
      message: string,
      code?: string,
      details?: Record<string, unknown>,
    ) {
      super(message);
      this.name = "SaleReturnServiceError";
      this.code = code;
      this.details = details;
    }
  }
  return {
    SaleReturnServiceError,
    useAuth: vi.fn(),
    saleVoidGet: vi.fn(),
  };
});

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/saleReturnService", () => ({
  SaleReturnServiceError: mocks.SaleReturnServiceError,
  saleVoidGet: mocks.saleVoidGet,
}));

const SESSION: ActiveCashierSession = { sessionId: "cs-1", epoch: 7 };
const SESSION_PARAMS = { cashierSessionId: "cs-1", epoch: 7 };

const DETAIL: SaleVoidDetail = {
  voidId: "void-1",
  voidNumber: "VOID-202612-003",
  saleId: "sale-1",
  saleNumber: "SAL-202612-014",
  soldAt: "2026-12-19T02:22:00Z",
  voidedAt: "2026-12-19T07:10:00Z",
  voidedBy: "u-admin",
  voidedByName: "Admin Rina",
  reason: "Salah input jumlah barang",
  totalFinal: "30500",
  cashRefund: "15500",
  nonCashRefund: "15000",
  nonCashRefundQris: "10000",
  nonCashRefundTransfer: "5000",
  creditCancelled: "0",
  cashSessionId: "cs-1",
  hasApproval: true,
};

function setRole(role: "OWNER" | "ADMIN" | "CASHIER") {
  mocks.useAuth.mockReturnValue({
    status: "authenticated",
    user: {
      id: "u-1",
      email: "u@example.test",
      fullName: "Pengguna",
      role,
    },
  });
}

function renderDetail(
  voidId = "void-1",
  session: ActiveCashierSession | null = SESSION,
) {
  return render(
    <CashierSessionProvider initialSession={session}>
      <MemoryRouter initialEntries={[`/penjualan/dibatalkan/${voidId}`]}>
        <Routes>
          <Route
            path="/penjualan/dibatalkan/:voidId"
            element={<SaleVoidDetailPage />}
          />
          <Route path="/penjualan" element={<div>HALAMAN RIWAYAT</div>} />
          <Route path="/penjualan/:saleId" element={<div>HALAMAN DETAIL</div>} />
          <Route path="/kasir" element={<div>HALAMAN KASIR</div>} />
        </Routes>
      </MemoryRouter>
    </CashierSessionProvider>,
  );
}

beforeEach(() => {
  vi.resetAllMocks();
  setRole("ADMIN");
  mocks.saleVoidGet.mockResolvedValue(DETAIL);
});

describe("SaleVoidDetailPage", () => {
  it("admin melihat rincian pembatalan lengkap dan tautan terkait", async () => {
    renderDetail("void-1", null);
    expect(
      await screen.findByRole("heading", { name: "Detail Pembatalan" }),
    ).toBeInTheDocument();
    expect(mocks.saleVoidGet).toHaveBeenCalledWith("void-1", null);
    expect(screen.getByText("VOID-202612-003")).toBeInTheDocument();
    expect(screen.getByText("Dibatalkan")).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "SAL-202612-014" }),
    ).toHaveAttribute("href", "/penjualan/sale-1");
    expect(screen.getByText(/19-12-2026, 09:22 WIB/)).toBeInTheDocument();
    expect(screen.getByText(/19-12-2026, 14:10 WIB/)).toBeInTheDocument();
    expect(screen.getByText("Admin Rina")).toBeInTheDocument();
    expect(screen.getByText("Dengan persetujuan")).toBeInTheDocument();
    expect(screen.getByText("Salah input jumlah barang")).toBeInTheDocument();

    expect(screen.getByText("Total transaksi")).toBeInTheDocument();
    expect(screen.getAllByText("Rp30.500").length).toBeGreaterThanOrEqual(1);
    expect(screen.getByText("Tunai dikembalikan dari laci")).toBeInTheDocument();
    expect(screen.getAllByText("Rp15.500").length).toBeGreaterThanOrEqual(1);
    expect(
      screen.getByText("QRIS dikembalikan (di luar laci)"),
    ).toBeInTheDocument();
    expect(screen.getAllByText("Rp10.000").length).toBeGreaterThanOrEqual(1);
    expect(
      screen.getByText("Transfer dikembalikan (di luar laci)"),
    ).toBeInTheDocument();
    expect(screen.getAllByText("Rp5.000").length).toBeGreaterThanOrEqual(1);
    expect(screen.getByText("Total non-tunai")).toBeInTheDocument();
    expect(screen.getAllByText("Rp15.000").length).toBeGreaterThanOrEqual(1);
    expect(screen.getByText("Piutang dibatalkan")).toBeInTheDocument();
    expect(screen.getAllByText("Rp0").length).toBeGreaterThanOrEqual(1);
    expect(screen.getByText("Stok kembali ke batch asal")).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "Kembali ke Daftar Dibatalkan" }),
    ).toHaveAttribute("href", "/penjualan?tab=dibatalkan");
    expect(document.body.textContent ?? "").not.toMatch(/Saldo Laci/i);
  });

  it("kasir membuka pembatalan penjual lain dalam 7 hari dengan sesi perangkat", async () => {
    setRole("CASHIER");
    // Pembatalan dilakukan Admin Rina (u-admin), pengguna login u-1:
    // server mengizinkan kasir membaca pembatalan siapa pun dalam 7 hari.
    mocks.saleVoidGet.mockResolvedValue({ ...DETAIL, hasApproval: false });
    renderDetail();

    expect(
      await screen.findByRole("heading", { name: "Detail Pembatalan" }),
    ).toBeInTheDocument();
    expect(mocks.saleVoidGet).toHaveBeenCalledWith("void-1", SESSION_PARAMS);
    expect(screen.getByText("Admin Rina")).toBeInTheDocument();
    expect(screen.getByText("Salah input jumlah barang")).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "SAL-202612-014" }),
    ).toHaveAttribute("href", "/penjualan/sale-1");
    expect(screen.getByText("Tanpa persetujuan")).toBeInTheDocument();
    const text = document.body.textContent ?? "";
    expect(text).not.toMatch(/Saldo Laci/i);
    expect(text).not.toMatch(/HPP|Laba Kotor|Kerugian|Alokasi Batch/);
  });

  it("kasir tanpa sesi perangkat melihat permintaan sesi kasir", async () => {
    setRole("CASHIER");
    renderDetail("void-1", null);
    expect(await screen.findByText("Sesi kasir belum aktif")).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "Ke Halaman Kasir" }),
    ).toHaveAttribute("href", "/kasir");
    expect(mocks.saleVoidGet).not.toHaveBeenCalled();
  });

  it("menampilkan galat dan dapat mencoba lagi", async () => {
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleVoidGet
      .mockRejectedValueOnce(
        new SaleReturnServiceError("Pembatalan tidak ditemukan.", "MD03"),
      )
      .mockResolvedValueOnce(DETAIL);
    renderDetail("void-1", null);
    expect(
      await screen.findByText("Pembatalan tidak ditemukan."),
    ).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    expect(await screen.findByText("VOID-202612-003")).toBeInTheDocument();
  });

  it("menampilkan akses ditolak saat AUTH2", async () => {
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleVoidGet.mockRejectedValue(
      new SaleReturnServiceError(
        "Kasir hanya boleh melihat pembatalan penjualan dalam 7 hari terakhir.",
        "AUTH2",
      ),
    );
    renderDetail("void-1", null);
    expect(
      await screen.findByText("Anda tidak memiliki akses ke data ini."),
    ).toBeInTheDocument();
    expect(
      screen.getByText(
        "Kasir hanya boleh melihat pembatalan penjualan dalam 7 hari terakhir.",
      ),
    ).toBeInTheDocument();
  });

  it("mengosongkan sesi dan mengarahkan ke /kasir saat SES03", async () => {
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleVoidGet.mockRejectedValue(
      new SaleReturnServiceError(
        "Sesi kasir telah kedaluwarsa. Silakan mulai sesi kasir kembali.",
        "SES03",
      ),
    );
    renderDetail("void-1", null);
    await waitFor(() =>
      expect(screen.getByText("HALAMAN KASIR")).toBeInTheDocument(),
    );
  });
});
