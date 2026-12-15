import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { StockDetailPage } from "./StockDetailPage";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  getProduct: vi.fn(),
  listStockSummary: vi.fn(),
  listStockBatches: vi.fn(),
  listStockCard: vi.fn(),
  setStockBatchStatus: vi.fn(),
}));

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/productService", () => ({
  ProductServiceError: class ProductServiceError extends Error {
    code?: string;
    constructor(message: string, code?: string) {
      super(message);
      this.name = "ProductServiceError";
      this.code = code;
    }
  },
  getProduct: mocks.getProduct,
}));
vi.mock("../services/stockService", () => ({
  StockServiceError: class StockServiceError extends Error {
    code?: string;
    details?: Record<string, unknown>;
    constructor(message: string, code?: string, details?: Record<string, unknown>) {
      super(message);
      this.name = "StockServiceError";
      this.code = code;
      this.details = details;
    }
  },
  listStockSummary: mocks.listStockSummary,
  listStockBatches: mocks.listStockBatches,
  listStockCard: mocks.listStockCard,
  setStockBatchStatus: mocks.setStockBatchStatus,
}));

const product = {
  id: "product-1",
  sku: "SKU-001",
  name: "Beras Pulen",
  category_id: "cat-1",
  base_unit_id: "unit-1",
  purchase_unit_id: "unit-1",
  sale_unit_id: "unit-1",
  min_stock: "5",
  is_active: true,
};

const batch = {
  batchId: "batch-1",
  batchCode: "B-0001",
  productId: "product-1",
  source: "OPENING",
  sourceRef: null,
  unitCost: "10000",
  quantityReceived: "10",
  receivedAt: "2026-12-01T01:00:00Z",
  expiresAt: "2027-01-05",
  status: "AVAILABLE",
  notes: null,
  warehouseQty: "7",
  storeQty: "3",
  totalQty: "10",
  fifoRank: 1,
  sellable: true,
};

const card = {
  movementId: "mov-1",
  movementAt: "2026-12-10T02:00:00Z",
  movementAtWib: "10-12-2026 09:00",
  movementDateWib: "10-12-2026",
  movementType: "TRANSFER_OUT",
  locationCode: "WAREHOUSE",
  locationName: "Gudang",
  batchId: "batch-1",
  batchCode: "B-0001",
  quantityDelta: "-2",
  balanceAfter: "8",
  referenceType: "STOCK_TRANSFER",
  referenceId: "transfer-1",
  reason: "Pindah ke toko",
  actorUserId: "admin-1",
  actorName: "Admin",
};

function page() {
  return (
    <MemoryRouter initialEntries={["/stok/product-1"]}>
      <Routes>
        <Route path="/stok/:productId" element={<StockDetailPage />} />
      </Routes>
    </MemoryRouter>
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
  mocks.getProduct.mockResolvedValue(product);
  mocks.listStockSummary.mockResolvedValue({
    items: [
      {
        productId: "product-1",
        sku: "SKU-001",
        name: "Beras Pulen",
        baseUnitId: "unit-1",
        baseUnitCode: "kg",
        baseUnitName: "Kilogram",
        minStock: "5",
        warehouseQty: "7",
        storeQty: "3",
        totalQty: "10",
        inventoryValue: "100000",
        isLow: false,
        isOut: false,
        hasExpiring: false,
        nearestExpiry: null,
        status: "OK",
      },
    ],
    total: 1,
    counts: { all: 1, low: 0, expiring: 0, out: 0 },
    limit: 50,
    offset: 0,
  });
  mocks.listStockBatches.mockResolvedValue({ items: [batch], total: 1, limit: 50, offset: 0 });
  mocks.listStockCard.mockResolvedValue({ items: [card], total: 1, limit: 50, offset: 0 });
  mocks.setStockBatchStatus.mockResolvedValue({
    batchId: "batch-1",
    batchCode: "B-0001",
    status: "QUARANTINE",
    updatedAt: "2026-12-14T02:00:00Z",
  });
});

describe("StockDetailPage", () => {
  it("menampilkan header, batch dengan kedaluwarsa DD-MM-YYYY dan HPP", async () => {
    render(page());

    expect(await screen.findByRole("heading", { name: "Beras Pulen" })).toBeInTheDocument();
    expect(await screen.findAllByText("B-0001")).not.toHaveLength(0);
    expect(screen.getAllByText(/05-01-2027/).length).toBeGreaterThan(0);
    expect(screen.getAllByText(/10\.000/).length).toBeGreaterThan(0);
    expect(screen.getAllByText("Saldo Gudang").length).toBeGreaterThan(0);
  });

  it("ADMIN dapat mengubah status batch lewat modal beralasan", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findAllByText("B-0001");

    await user.click(screen.getAllByRole("button", { name: /Ubah status/i })[0] as HTMLElement);
    await user.selectOptions(screen.getByLabelText("Status baru"), "QUARANTINE");
    await user.type(screen.getByLabelText("Alasan perubahan status"), "kemasan rusak");
    await user.click(screen.getByRole("button", { name: "Simpan status" }));

    await waitFor(() =>
      expect(mocks.setStockBatchStatus).toHaveBeenCalledWith({
        batchId: "batch-1",
        status: "QUARANTINE",
        reason: "kemasan rusak",
      }),
    );
  });

  it("menolak alasan terlalu pendek di modal", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findAllByText("B-0001");

    await user.click(screen.getAllByRole("button", { name: /Ubah status/i })[0] as HTMLElement);
    await user.type(screen.getByLabelText("Alasan perubahan status"), "ab");
    await user.click(screen.getByRole("button", { name: "Simpan status" }));

    expect(await screen.findByText(/minimal 3 karakter/i)).toBeInTheDocument();
    expect(mocks.setStockBatchStatus).not.toHaveBeenCalled();
  });

  it("OWNER tidak melihat tombol ubah status", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
    render(page());

    await screen.findAllByText("B-0001");
    expect(screen.queryByRole("button", { name: /Ubah status/i })).not.toBeInTheDocument();
  });

  it("tab Kartu Stok menampilkan jenis Indonesia, delta, dan referensi", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findAllByText("B-0001");

    await user.click(screen.getByRole("tab", { name: "Kartu Stok" }));

    expect(await screen.findAllByText(/Pindah keluar/i)).not.toHaveLength(0);
    expect(screen.getAllByText(/10-12-2026 09:00/).length).toBeGreaterThan(0);
    expect(screen.getAllByText(/transfer-1/).length).toBeGreaterThan(0);
    expect(mocks.listStockCard).toHaveBeenCalledWith(
      expect.objectContaining({ productId: "product-1" }),
    );
  });
});
