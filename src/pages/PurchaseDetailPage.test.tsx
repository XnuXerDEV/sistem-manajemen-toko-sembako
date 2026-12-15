import { render, screen } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { PurchaseDetailPage } from "./PurchaseDetailPage";

const mocks = vi.hoisted(() => ({ getPurchase: vi.fn() }));

vi.mock("../services/purchaseService", () => ({
  PurchaseServiceError: class PurchaseServiceError extends Error {
    code?: string;
    constructor(message: string, code?: string) {
      super(message);
      this.name = "PurchaseServiceError";
      this.code = code;
    }
  },
  getPurchase: mocks.getPurchase,
}));

const detail = {
  purchaseId: "pur-1",
  docNumber: "PUR-202612-001",
  purchaseDate: "2026-12-10",
  supplierId: "sup-1",
  supplierName: "Supplier A",
  supplierIsTemporary: false,
  supplierInvoice: "INV-1",
  locationId: "loc-wh",
  locationCode: "WAREHOUSE",
  locationName: "Gudang",
  subtotal: "480000",
  discount: "8024",
  total: "471976",
  paidTotal: "100000",
  remaining: "371976",
  paymentStatus: "PARTIAL",
  note: "nota pertama",
  createdAt: "2026-12-10T01:00:00Z",
  createdBy: "admin-1",
  createdByName: "Admin",
  itemCount: 1,
  items: [
    {
      purchaseItemId: "pi-1",
      productId: "product-1",
      productName: "Beras Pulen",
      sku: "SKU-001",
      unitId: "unit-karung",
      unitCode: "karung",
      unitName: "Karung",
      quantity: "2",
      unitPrice: "240000",
      factorToBase: "25",
      baseQuantity: "50",
      lineTotal: "480000",
      discountAllocated: "8024",
      lineNet: "471976",
      unitCost: "9440",
      roundingDiff: "-24",
      expiresAt: "2027-01-05",
      batchId: "batch-1",
      batchCode: "B-9001",
      batchStatus: "AVAILABLE",
    },
  ],
  payments: [
    {
      paymentId: "pay-1",
      amount: "100000",
      method: "CASH",
      paidAt: "2026-12-10T02:00:00Z",
      note: null,
      createdBy: "admin-1",
      createdByName: "Admin",
    },
  ],
};

function page() {
  return (
    <MemoryRouter initialEntries={["/pembelian/pur-1"]}>
      <Routes>
        <Route path="/pembelian/:purchaseId" element={<PurchaseDetailPage />} />
      </Routes>
    </MemoryRouter>
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.getPurchase.mockResolvedValue(detail);
});

describe("PurchaseDetailPage", () => {
  it("menampilkan header, item dengan tautan batch, ringkasan, dan pembayaran awal", async () => {
    render(page());

    expect(await screen.findByRole("heading", { name: "PUR-202612-001" })).toBeInTheDocument();
    expect(screen.getAllByText("Beras Pulen").length).toBeGreaterThan(0);
    expect(screen.getAllByText(/9\.440/).length).toBeGreaterThan(0);
    const batchLink = screen.getAllByRole("link", { name: "B-9001" })[0] as HTMLElement;
    expect(batchLink).toHaveAttribute("href", "/stok/product-1");
    expect(screen.getByText("Riwayat Pembayaran")).toBeInTheDocument();
    expect(screen.getByText("Pembayaran awal")).toBeInTheDocument();
    expect(screen.getAllByText(/471\.976/).length).toBeGreaterThan(0);
    expect(screen.queryByRole("button", { name: /Bayar Utang/i })).not.toBeInTheDocument();
  });

  it("galat MD03 ditampilkan jelas", async () => {
    const { PurchaseServiceError } = await import("../services/purchaseService");
    mocks.getPurchase.mockRejectedValue(
      new PurchaseServiceError("Pembelian tidak ditemukan.", "MD03"),
    );
    render(page());

    expect(await screen.findByText(/Pembelian tidak ditemukan\./i)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /Muat Ulang Data/i })).toBeInTheDocument();
  });
});
