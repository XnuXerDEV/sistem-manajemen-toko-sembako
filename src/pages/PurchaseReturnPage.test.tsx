import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { PurchaseReturnPage } from "./PurchaseReturnPage";
import type {
  PurchaseReturnableResult,
  PurchaseReturnPreviewResult,
  PurchaseReturnCreateResult,
} from "../services/purchaseReturnService";

const mocks = vi.hoisted(() => {
  class PurchaseReturnServiceError extends Error {
    code?: string;
    details?: Record<string, unknown>;
    constructor(
      message: string,
      code?: string,
      details?: Record<string, unknown>,
    ) {
      super(message);
      this.name = "PurchaseReturnServiceError";
      this.code = code;
      this.details = details;
    }
  }
  return {
    PurchaseReturnServiceError,
    useAuth: vi.fn(),
    purchaseReturnableGet: vi.fn(),
    purchaseReturnPreview: vi.fn(),
    purchaseReturnCreate: vi.fn(),
  };
});

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/purchaseReturnService", () => ({
  PurchaseReturnServiceError: mocks.PurchaseReturnServiceError,
  purchaseReturnableGet: mocks.purchaseReturnableGet,
  purchaseReturnPreview: mocks.purchaseReturnPreview,
  purchaseReturnCreate: mocks.purchaseReturnCreate,
}));

const RETURNABLE: PurchaseReturnableResult = {
  purchaseId: "pur-1",
  docNumber: "PUR-202612-003",
  supplierName: "PT Sumber Pangan Jaya",
  items: [
    {
      purchaseItemId: "pi-1",
      productId: "p-1",
      productName: "Beras Pandan Wangi",
      sku: "BRG-001",
      unitId: "u-karung",
      unitCode: "karung",
      unitName: "Karung",
      quantityBeli: "10",
      quantityReturned: "0",
      quantityReturnable: "10",
      baseQuantity: "250",
      unitPrice: "295000",
      batchId: "b-1",
      batchCode: "B-0194",
    },
  ],
};

const PAID_PREVIEW: PurchaseReturnPreviewResult = {
  purchaseId: "pur-1",
  docNumber: "PUR-202612-003",
  totalValue: "2950000",
  payableReduction: "0",
  refundReceived: "2950000",
  isFullReturn: false,
  sisaUtangSebelum: "0",
  items: [
    {
      purchaseItemId: "pi-1",
      productId: "p-1",
      productName: "Beras Pandan Wangi",
      sku: "BRG-001",
      unitId: "u-karung",
      unitCode: "karung",
      unitName: "Karung",
      quantityBeli: "10",
      quantityReturnable: "10",
      quantityRetur: "10",
      baseQuantityRetur: "250",
      valueRetur: "2950000",
      lineNet: "2950000",
      valueSisa: "0",
      quantitySisa: "0",
      stokTersedia: "250",
      batchId: "b-1",
      batchCode: "B-0194",
    },
  ],
};

const CREATE_RESULT: PurchaseReturnCreateResult = {
  returnId: "ret-1",
  returnNumber: "PRT-202612-002",
  purchaseId: "pur-1",
  docNumber: "PUR-202612-003",
  returnedAt: "2026-12-22T08:00:00Z",
  returnedBy: "u-admin",
  reason: "Barang rusak",
  totalValue: "2950000",
  payableReduction: "0",
  refundReceived: "2950000",
  isFullReturn: false,
  idempotencyKey: "idk-1",
};

function page() {
  return (
    <MemoryRouter initialEntries={["/pembelian/pur-1/retur"]}>
      <Routes>
        <Route
          path="/pembelian/:purchaseId/retur"
          element={<PurchaseReturnPage />}
        />
      </Routes>
    </MemoryRouter>
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
  mocks.purchaseReturnableGet.mockResolvedValue(RETURNABLE);
  mocks.purchaseReturnPreview.mockResolvedValue(PAID_PREVIEW);
  mocks.purchaseReturnCreate.mockResolvedValue(CREATE_RESULT);
});

describe("PurchaseReturnPage", () => {
  it("pembelian PAID dapat dipratinjau (utang berkurang 0, uang kembali transfer) dan disimpan", async () => {
    render(page());

    expect(await screen.findByText("Beras Pandan Wangi")).toBeInTheDocument();
    expect(mocks.purchaseReturnableGet).toHaveBeenCalledWith("pur-1");

    fireEvent.change(screen.getByLabelText("Jumlah retur"), {
      target: { value: "10" },
    });

    await waitFor(
      () => expect(mocks.purchaseReturnPreview).toHaveBeenCalledTimes(1),
      { timeout: 2000 },
    );
    expect(mocks.purchaseReturnPreview).toHaveBeenCalledWith("pur-1", [
      { purchaseItemId: "pi-1", quantity: "10" },
    ]);

    expect(
      await screen.findByText("Mengurangi utang ke supplier"),
    ).toBeInTheDocument();
    expect(
      screen.getByText("Uang kembali dari supplier (transfer)"),
    ).toBeInTheDocument();
    expect(screen.getAllByText("Rp0").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Rp2.950.000").length).toBeGreaterThan(0);
    expect(
      screen.getByText(/Dicatat saja, tidak menyentuh laci kas/),
    ).toBeInTheDocument();

    fireEvent.change(screen.getByLabelText("Alasan retur ke supplier"), {
      target: { value: "Barang rusak" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Lanjut ke Alasan" }));

    const saveButton = await screen.findByRole("button", {
      name: "Simpan Retur Supplier",
    });
    await waitFor(() => expect(saveButton).not.toBeDisabled());
    fireEvent.click(saveButton);

    await waitFor(() =>
      expect(mocks.purchaseReturnCreate).toHaveBeenCalledTimes(1),
    );
    expect(mocks.purchaseReturnCreate).toHaveBeenCalledWith({
      purchaseId: "pur-1",
      items: [{ purchaseItemId: "pi-1", quantity: "10" }],
      reason: "Barang rusak",
      idempotencyKey: expect.any(String),
    });

    expect(
      await screen.findByText("Retur Supplier Tersimpan"),
    ).toBeInTheDocument();
    expect(screen.getByText("PRT-202612-002")).toBeInTheDocument();
    expect(screen.getByText(/Uang kembali transfer/)).toBeInTheDocument();
  });

  it("pembelian belum pernah diretur tetap menampilkan baris yang bisa diretur", async () => {
    mocks.purchaseReturnPreview.mockResolvedValue({
      ...PAID_PREVIEW,
      payableReduction: "2950000",
      refundReceived: "0",
      sisaUtangSebelum: "2950000",
    });
    render(page());

    expect(await screen.findByText("Beras Pandan Wangi")).toBeInTheDocument();
    expect(
      screen.getByText(/sudah diretur 0 karung · sisa bisa diretur 10 karung/),
    ).toBeInTheDocument();
  });
});
