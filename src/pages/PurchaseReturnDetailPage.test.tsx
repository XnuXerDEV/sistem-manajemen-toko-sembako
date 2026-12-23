import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { PurchaseReturnDetailPage } from "./PurchaseReturnDetailPage";
import type { PurchaseReturnDetail } from "../services/purchaseReturnService";

const mocks = vi.hoisted(() => {
  class PurchaseReturnServiceError extends Error {
    code?: string;
    details?: Record<string, unknown>;
    kind: string;
    constructor(
      message: string,
      code?: string,
      details?: Record<string, unknown>,
      kind = "business",
    ) {
      super(message);
      this.name = "PurchaseReturnServiceError";
      this.code = code;
      this.details = details;
      this.kind = kind;
    }
  }
  return {
    PurchaseReturnServiceError,
    useAuth: vi.fn(),
    purchaseReturnGet: vi.fn(),
  };
});

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/purchaseReturnService", () => ({
  PurchaseReturnServiceError: mocks.PurchaseReturnServiceError,
  purchaseReturnGet: mocks.purchaseReturnGet,
}));

const DETAIL: PurchaseReturnDetail = {
  returnId: "ret-1",
  returnNumber: "PRT-202612-002",
  purchaseId: "pur-1",
  docNumber: "PUR-202612-003",
  returnedAt: "2026-12-22T08:00:00Z",
  returnedBy: "Admin Toko",
  reason: "Barang rusak saat pengiriman",
  totalValue: "590000",
  payableReduction: "400000",
  refundReceived: "190000",
  isFullReturn: false,
  items: [
    {
      purchaseReturnItemId: "pri-1",
      purchaseItemId: "pi-1",
      productId: "p-1",
      productName: "Beras Pandan Wangi",
      sku: "BRG-001",
      unitId: "u-1",
      unitCode: "karung",
      unitName: "Karung",
      batchId: "b-1",
      batchCode: "B-0194",
      quantity: "2",
      baseQuantity: "50",
      value: "590000",
    },
  ],
  allocations: [
    {
      purchaseReturnAllocationId: "pra-1",
      purchaseReturnItemId: "pri-1",
      locationId: "loc-gudang",
      quantity: "50",
      stockMovementId: "sm-1",
    },
  ],
};

function page(path = "/pembelian/retur/ret-1") {
  return (
    <MemoryRouter initialEntries={[path]}>
      <Routes>
        <Route
          path="/pembelian/retur/:returnId"
          element={<PurchaseReturnDetailPage />}
        />
      </Routes>
    </MemoryRouter>
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
  mocks.purchaseReturnGet.mockResolvedValue(DETAIL);
});

describe("PurchaseReturnDetailPage", () => {
  it("OWNER dapat membaca detail retur dengan nama produk dari penggabungan purchase_get", async () => {
    render(page());

    expect(mocks.purchaseReturnGet).toHaveBeenCalledWith("ret-1");
    expect(
      await screen.findByText("PRT-202612-002"),
    ).toBeInTheDocument();
    expect(screen.getByText("Retur Sebagian")).toBeInTheDocument();
    expect(screen.getAllByText("Beras Pandan Wangi").length).toBeGreaterThan(0);
    expect(screen.getByText("BRG-001")).toBeInTheDocument();
    expect(screen.getAllByText("B-0194").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Rp590.000").length).toBeGreaterThan(0);
    expect(screen.getByText("Rp400.000")).toBeInTheDocument();
    expect(screen.getByText("Rp190.000")).toBeInTheDocument();
    expect(screen.getByText("Barang rusak saat pengiriman")).toBeInTheDocument();
    expect(screen.getByText("Alokasi Lokasi Stok")).toBeInTheDocument();
  });

  it("ADMIN dapat membaca detail retur", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
    render(page());

    expect(await screen.findByText("PRT-202612-002")).toBeInTheDocument();
    expect(mocks.purchaseReturnGet).toHaveBeenCalledWith("ret-1");
  });

  it("kasir ditolak tanpa memanggil layanan", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "CASHIER" } });
    render(page());

    expect(
      await screen.findByText("Anda tidak memiliki akses ke data ini."),
    ).toBeInTheDocument();
    expect(
      screen.getByText("Hanya Owner atau Admin yang dapat melihat retur supplier."),
    ).toBeInTheDocument();
    expect(mocks.purchaseReturnGet).not.toHaveBeenCalled();
  });

  it("AUTH2 dari server ditampilkan sebagai penolakan akses yang ramah", async () => {
    mocks.purchaseReturnGet.mockRejectedValue(
      new mocks.PurchaseReturnServiceError(
        "AUTH2: Hanya OWNER atau ADMIN yang boleh membaca data persediaan ini.",
        "AUTH2",
        undefined,
        "business",
      ),
    );
    render(page());

    expect(
      await screen.findByText(
        "AUTH2: Hanya OWNER atau ADMIN yang boleh membaca data persediaan ini.",
      ),
    ).toBeInTheDocument();
    expect(
      screen.getByText("Anda tidak memiliki akses ke data ini."),
    ).toBeInTheDocument();
    expect(screen.queryByText(/Gagal memuat data/)).not.toBeInTheDocument();
    expect(
      screen.queryByText(/mengubah persediaan/),
    ).not.toBeInTheDocument();
  });

  it("galat bisnis menampilkan kode + pesan server dan dapat dicoba lagi", async () => {
    const user = userEvent.setup();
    mocks.purchaseReturnGet
      .mockRejectedValueOnce(
        new mocks.PurchaseReturnServiceError(
          "PRT01: Retur supplier tidak ditemukan.",
          "PRT01",
          undefined,
          "business",
        ),
      )
      .mockResolvedValueOnce(DETAIL);
    render(page());

    expect(
      await screen.findByText("PRT01: Retur supplier tidak ditemukan."),
    ).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Coba lagi" }));
    await waitFor(() =>
      expect(mocks.purchaseReturnGet).toHaveBeenCalledTimes(2),
    );
    expect(await screen.findByText("PRT-202612-002")).toBeInTheDocument();
  });
});
