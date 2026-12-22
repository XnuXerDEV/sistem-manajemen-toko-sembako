import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import {
  CashierSessionProvider,
  type ActiveCashierSession,
} from "../components/CashierSessionContext";
import { SaleReturnDetailPage } from "./SaleReturnDetailPage";
import type { SaleReturnDetail } from "../services/saleReturnService";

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
    saleReturnGet: vi.fn(),
  };
});

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/saleReturnService", () => ({
  SaleReturnServiceError: mocks.SaleReturnServiceError,
  saleReturnGet: mocks.saleReturnGet,
  isSaleReturnManagerItem: (item: object) => "allocations" in item,
}));

const SESSION: ActiveCashierSession = { sessionId: "cs-1", epoch: 7 };
const SESSION_PARAMS = { cashierSessionId: "cs-1", epoch: 7 };

const DETAIL_MANAGER: SaleReturnDetail = {
  returnId: "ret-1",
  returnNumber: "RET-202612-003",
  saleId: "sale-1",
  saleNumber: "SAL-202612-014",
  returnedAt: "2026-12-19T04:15:00Z",
  returnedBy: "u-k1",
  returnedByName: "Siti Rahma",
  customerId: "c-1",
  reason: "Kemasan rusak",
  refundMethod: "CASH",
  refundTotal: "16950",
  creditReduction: "0",
  payoutAmount: "16950",
  roundingRefunded: "0",
  isFullReturn: false,
  lossAmount: "9300",
  items: [
    {
      saleItemId: "si-1",
      productId: "p-1",
      productName: "Beras Pandan Wangi",
      quantity: "1",
      condition: "UNSELLABLE",
      refundAmount: "16950",
      sku: "BRG-001",
      baseQuantity: "1",
      lossAmount: "9300",
      allocations: [
        {
          saleBatchAllocationId: "sba-1",
          originalBatchId: "b-1",
          originalBatchCode: "B-0194",
          newBatchId: "b-2",
          newBatchCode: "B-0195",
          newBatchStatus: "QUARANTINE",
          quantity: "1",
          unitCost: "9300",
          expiresAt: "2027-01-01",
        },
      ],
    },
  ],
};

const DETAIL_CASHIER: SaleReturnDetail = {
  ...DETAIL_MANAGER,
  lossAmount: null,
  items: [
    {
      saleItemId: "si-1",
      productId: "p-1",
      productName: "Beras Pandan Wangi",
      quantity: "1",
      condition: "SELLABLE",
      refundAmount: "16950",
    },
  ],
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
  returnId = "ret-1",
  session: ActiveCashierSession | null = SESSION,
) {
  return render(
    <CashierSessionProvider initialSession={session}>
      <MemoryRouter initialEntries={[`/penjualan/retur/${returnId}`]}>
        <Routes>
          <Route
            path="/penjualan/retur/:returnId"
            element={<SaleReturnDetailPage />}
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
  setRole("OWNER");
  mocks.saleReturnGet.mockResolvedValue(DETAIL_MANAGER);
});

describe("SaleReturnDetailPage", () => {
  it("owner/admin melihat rincian retur, alokasi batch asal/baru, dan kerugian", async () => {
    renderDetail("ret-1", null);
    expect(
      await screen.findByRole("heading", { name: "Detail Retur" }),
    ).toBeInTheDocument();
    expect(mocks.saleReturnGet).toHaveBeenCalledWith("ret-1", null);
    expect(screen.getByText("RET-202612-003")).toBeInTheDocument();
    expect(screen.getByText("Retur sebagian")).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "SAL-202612-014" }),
    ).toHaveAttribute("href", "/penjualan/sale-1");
    expect(screen.getByText(/19-12-2026, 11:15 WIB/)).toBeInTheDocument();
    expect(screen.getByText("Siti Rahma")).toBeInTheDocument();
    expect(screen.getByText("Tunai")).toBeInTheDocument();
    expect(screen.getByText("Kemasan rusak")).toBeInTheDocument();
    expect(screen.getByText(/Beras Pandan Wangi/)).toBeInTheDocument();
    expect(screen.getByText(/BRG-001 · 1 satuan dasar/)).toBeInTheDocument();
    expect(screen.getByText("Kerugian Rp9.300")).toBeInTheDocument();
    expect(screen.getAllByText("Kerugian barang tidak layak").length).toBe(1);
    const table = screen.getByRole("table");
    for (const heading of [
      "Batch Asal",
      "Batch Baru",
      "Status",
      "Jumlah",
      "HPP/Unit",
      "Kedaluwarsa",
    ]) {
      expect(
        screen.getByRole("columnheader", { name: heading }),
      ).toBeInTheDocument();
    }
    expect(screen.getAllByText("B-0194").length).toBeGreaterThanOrEqual(1);
    expect(screen.getByText("B-0195")).toBeInTheDocument();
    expect(screen.getByText("Karantina")).toBeInTheDocument();
    expect(screen.getByText("01-01-2027")).toBeInTheDocument();
    expect(screen.getAllByText("Rp9.300").length).toBeGreaterThanOrEqual(1);
    expect(
      screen.getByRole("link", { name: "Kembali ke Daftar Retur" }),
    ).toHaveAttribute("href", "/penjualan?tab=retur");
    const text = document.body.textContent ?? "";
    expect(text).not.toMatch(/Saldo Laci/i);
    expect(table).toBeInTheDocument();
  });

  it("kasir membuka retur penjual lain dalam 7 hari tanpa kerugian, HPP, atau alokasi batch", async () => {
    setRole("CASHIER");
    // Retur dibuat oleh Siti Rahma (u-k1), sedangkan pengguna login u-1:
    // server mengizinkan kasir membaca retur siapa pun dalam 7 hari terakhir.
    mocks.saleReturnGet.mockResolvedValue(DETAIL_CASHIER);
    renderDetail();

    expect(
      await screen.findByRole("heading", { name: "Detail Retur" }),
    ).toBeInTheDocument();
    expect(mocks.saleReturnGet).toHaveBeenCalledWith("ret-1", SESSION_PARAMS);
    expect(screen.getByText("Siti Rahma")).toBeInTheDocument();
    expect(screen.getByText("Kemasan rusak")).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "SAL-202612-014" }),
    ).toHaveAttribute("href", "/penjualan/sale-1");
    expect(screen.getByText("Beras Pandan Wangi")).toBeInTheDocument();
    expect(screen.getByText(/1 · Layak jual/)).toBeInTheDocument();
    expect(screen.queryByRole("table")).not.toBeInTheDocument();
    expect(screen.queryByText(/Kerugian/)).not.toBeInTheDocument();
    expect(screen.queryByText(/Alokasi Batch/)).not.toBeInTheDocument();
    expect(screen.queryByText(/HPP/)).not.toBeInTheDocument();
    expect(screen.queryByText(/B-0194/)).not.toBeInTheDocument();
    expect(document.body.textContent ?? "").not.toMatch(/Saldo Laci/i);
  });

  it("kasir tanpa sesi perangkat melihat permintaan sesi kasir", async () => {
    setRole("CASHIER");
    renderDetail("ret-1", null);
    expect(await screen.findByText("Sesi kasir belum aktif")).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "Ke Halaman Kasir" }),
    ).toHaveAttribute("href", "/kasir");
    expect(mocks.saleReturnGet).not.toHaveBeenCalled();
  });

  it("menampilkan galat dan dapat mencoba lagi", async () => {
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleReturnGet
      .mockRejectedValueOnce(
        new SaleReturnServiceError("Retur tidak ditemukan.", "MD03"),
      )
      .mockResolvedValueOnce(DETAIL_MANAGER);
    renderDetail("ret-1", null);
    expect(
      await screen.findByText("Retur tidak ditemukan."),
    ).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    expect(
      await screen.findByText("RET-202612-003"),
    ).toBeInTheDocument();
  });

  it("menampilkan akses ditolak saat AUTH2", async () => {
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleReturnGet.mockRejectedValue(
      new SaleReturnServiceError(
        "Kasir hanya boleh melihat retur penjualan dalam 7 hari terakhir.",
        "AUTH2",
      ),
    );
    renderDetail("ret-1", null);
    expect(
      await screen.findByText("Anda tidak memiliki akses ke data ini."),
    ).toBeInTheDocument();
    expect(
      screen.getByText(
        "Kasir hanya boleh melihat retur penjualan dalam 7 hari terakhir.",
      ),
    ).toBeInTheDocument();
  });

  it("mengosongkan sesi dan mengarahkan ke /kasir saat SES02", async () => {
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleReturnGet.mockRejectedValue(
      new SaleReturnServiceError(
        "Sesi kasir tidak lagi aktif. Silakan mulai sesi kasir kembali.",
        "SES02",
      ),
    );
    renderDetail("ret-1", null);
    await waitFor(() =>
      expect(screen.getByText("HALAMAN KASIR")).toBeInTheDocument(),
    );
  });
});
