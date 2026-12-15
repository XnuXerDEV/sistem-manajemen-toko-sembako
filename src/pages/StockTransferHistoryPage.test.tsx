import { render, screen } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { StockTransferHistoryPage } from "./StockTransferHistoryPage";
import { StockTransferDetailPage } from "./StockTransferDetailPage";

const mocks = vi.hoisted(() => ({
  listStockTransfers: vi.fn(),
  getStockTransfer: vi.fn(),
}));

vi.mock("../services/stockService", () => ({
  StockServiceError: class StockServiceError extends Error {
    code?: string;
    constructor(message: string, code?: string) {
      super(message);
      this.name = "StockServiceError";
      this.code = code;
    }
  },
  listStockTransfers: mocks.listStockTransfers,
  getStockTransfer: mocks.getStockTransfer,
}));

const listItem = {
  transferId: "transfer-1",
  docNumber: "TRF-202612-001",
  direction: "WAREHOUSE_TO_STORE",
  createdAt: "2026-12-14T02:00:00Z",
  itemCount: 1,
  createdBy: "admin-1",
  createdByName: "Admin",
  requestId: "req-1",
  requestNumber: "REQ-202612-001",
};

const detail = {
  ...listItem,
  fromLocationCode: "WAREHOUSE",
  fromLocationName: "Gudang",
  toLocationCode: "STORE",
  toLocationName: "Toko",
  note: "untuk rak",
  items: [
    {
      transferItemId: "ti-1",
      productId: "product-1",
      productName: "Beras Pulen",
      sku: "SKU-001",
      quantity: "3",
      allocations: [
        {
          allocationId: "a-1",
          batchId: "batch-1",
          batchCode: "B-0001",
          quantity: "3",
          unitCost: "10000",
          receivedAt: "2026-12-01T01:00:00Z",
          expiresAt: null,
        },
      ],
    },
  ],
};

beforeEach(() => {
  vi.clearAllMocks();
  mocks.listStockTransfers.mockResolvedValue({ items: [listItem], total: 1, limit: 50, offset: 0 });
  mocks.getStockTransfer.mockResolvedValue(detail);
});

describe("StockTransferHistoryPage + Detail", () => {
  it("riwayat menampilkan nomor TRF, arah, pelaksana, dan nomor REQ", async () => {
    render(
      <MemoryRouter initialEntries={["/stok/pindah/riwayat"]}>
        <Routes>
          <Route path="/stok/pindah/riwayat" element={<StockTransferHistoryPage />} />
        </Routes>
      </MemoryRouter>,
    );

    expect(await screen.findAllByText("TRF-202612-001")).not.toHaveLength(0);
    expect(screen.getAllByText(/Gudang ke Toko/).length).toBeGreaterThan(0);
    expect(screen.getAllByText("REQ-202612-001").length).toBeGreaterThan(0);
    expect(screen.getAllByRole("link", { name: /Detail/i }).length).toBeGreaterThan(0);
  });

  it("detail menampilkan item dan alokasi batch dengan HPP", async () => {
    render(
      <MemoryRouter initialEntries={["/stok/pindah/riwayat/transfer-1"]}>
        <Routes>
          <Route path="/stok/pindah/riwayat/:transferId" element={<StockTransferDetailPage />} />
        </Routes>
      </MemoryRouter>,
    );

    expect(await screen.findByRole("heading", { name: "TRF-202612-001" })).toBeInTheDocument();
    expect(screen.getAllByText(/B-0001/).length).toBeGreaterThan(0);
    expect(screen.getAllByText(/10\.000/).length).toBeGreaterThan(0);
    expect(screen.getAllByText(/Beras Pulen/).length).toBeGreaterThan(0);
    expect(mocks.getStockTransfer).toHaveBeenCalledWith("transfer-1");
  });
});
