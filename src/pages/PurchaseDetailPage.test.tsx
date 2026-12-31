import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { PurchaseDetailPage } from "./PurchaseDetailPage";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  getPurchase: vi.fn(),
  recordSupplierPayment: vi.fn(),
  purchaseReturnList: vi.fn(),
  newIdempotencyKey: vi.fn(),
}));



vi.mock("../utils/idempotency", () => {
  let instance: { sig: string | null; key: string | null } | null = null;
  return {
    newIdempotencyKey: mocks.newIdempotencyKey,
    payloadSignature: (payload: unknown) => JSON.stringify(payload),
    createPayloadBoundKey: (createKey = mocks.newIdempotencyKey) => {
      let signature: string | null = null;
      let key: string | null = null;
      return {
        get: (payload: unknown) => {
          const next = JSON.stringify(payload);
          if (key === null || signature !== next) {
            signature = next;
            key = createKey();
          }
          return key;
        },
        reset: () => {
          signature = null;
          key = null;
        },
      };
    },
    usePayloadIdempotencyKey: () => {
      if (!instance) {
        instance = { sig: null, key: null };
      }
      const state: { sig: string | null; key: string | null } = instance;
      return {
        get: (payload: unknown) => {
          const next = JSON.stringify(payload);
          if (state.key === null || state.sig !== next) {
            state.sig = next;
            state.key = mocks.newIdempotencyKey();
          }
          return state.key;
        },
        reset: () => {
          state.sig = null;
          state.key = null;
        },
      };
    },
  };
});

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/purchaseService", () => ({
  PurchaseServiceError: class PurchaseServiceError extends Error {
    code?: string;
    details?: Record<string, unknown>;
    constructor(message: string, code?: string, details?: Record<string, unknown>) {
      super(message);
      this.name = "PurchaseServiceError";
      this.code = code;
      this.details = details;
    }
  },
  getPurchase: mocks.getPurchase,
  recordSupplierPayment: mocks.recordSupplierPayment,
  newIdempotencyKey: mocks.newIdempotencyKey,
}));
vi.mock("../services/purchaseReturnService", () => ({
  PurchaseReturnServiceError: class PurchaseReturnServiceError extends Error {
    code?: string;
    details?: Record<string, unknown>;
    constructor(message: string, code?: string, details?: Record<string, unknown>) {
      super(message);
      this.name = "PurchaseReturnServiceError";
      this.code = code;
      this.details = details;
    }
  },
  purchaseReturnList: mocks.purchaseReturnList,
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
  returnedTotal: "0",
  remaining: "371976",
  paymentStatus: "PARTIAL",
  returnStatus: "NONE",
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
  let keyCounter = 0;
  mocks.newIdempotencyKey.mockImplementation(() => `key-${++keyCounter}`);
  mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
  mocks.getPurchase.mockResolvedValue(detail);
  mocks.purchaseReturnList.mockResolvedValue({
    items: [],
    total: 0,
    limit: 50,
    offset: 0,
  });
  mocks.recordSupplierPayment.mockResolvedValue({
    paymentId: "pay-2",
    purchaseId: "pur-1",
    docNumber: "PUR-202612-001",
    amount: "100000",
    method: "TRANSFER",
    paidAt: "2026-12-15T02:00:00Z",
    note: null,
    paidTotal: "200000",
    remaining: "271976",
    paymentStatus: "PARTIAL",
    idempotencyKey: "key-1",
  });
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
    expect(screen.getByRole("button", { name: /Bayar Utang/i })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: /Lihat utang supplier ini/i })).toHaveAttribute(
      "href",
      "/pembelian/utang/sup-1",
    );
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

  it("ADMIN membayar sebagian lewat dialog lalu detail dimuat ulang", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "PUR-202612-001" });

    await user.click(screen.getByRole("button", { name: /Bayar Utang/i }));
    const amountInput = screen.getByLabelText(/Jumlah bayar/);
    expect(amountInput).toHaveValue("371976");
    expect(screen.getAllByText(/371\.976/).length).toBeGreaterThan(0);
    await user.clear(amountInput);
    await user.type(amountInput, "100000");
    await user.selectOptions(screen.getByLabelText("Metode pembayaran"), "TRANSFER");
    await user.click(screen.getByRole("button", { name: "Catat pembayaran" }));

    await waitFor(() => expect(mocks.recordSupplierPayment).toHaveBeenCalledTimes(1));
    expect(mocks.recordSupplierPayment).toHaveBeenCalledWith({
      purchaseId: "pur-1",
      amount: "100000",
      method: "TRANSFER",
      note: null,
      idempotencyKey: "key-1",
    });
    expect(await screen.findByText(/Pembayaran Rp100\.000 tercatat\. Sisa utang Rp271\.976/i)).toBeInTheDocument();
    expect(mocks.getPurchase).toHaveBeenCalledTimes(2);
  });

  it("jumlah melebihi sisa ditolak di klien tanpa memanggil RPC", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "PUR-202612-001" });

    await user.click(screen.getByRole("button", { name: /Bayar Utang/i }));
    const amountInput = screen.getByLabelText(/Jumlah bayar/);
    await user.clear(amountInput);
    await user.type(amountInput, "999999");
    await user.click(screen.getByRole("button", { name: "Catat pembayaran" }));

    expect(await screen.findByText(/melebihi sisa utang Rp371\.976/i)).toBeInTheDocument();
    expect(mocks.recordSupplierPayment).not.toHaveBeenCalled();
  });

  it("OWNER tanpa tombol Bayar Utang", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
    render(page());
    await screen.findByRole("heading", { name: "PUR-202612-001" });

    expect(screen.queryByRole("button", { name: /Bayar Utang/i })).not.toBeInTheDocument();
    expect(screen.getByRole("link", { name: /Lihat utang supplier ini/i })).toBeInTheDocument();
  });

  it("supplier sementara tanpa tombol Bayar Utang", async () => {
    mocks.getPurchase.mockResolvedValue({
      ...detail,
      supplierId: null,
      supplierName: "Toko Sumber",
      supplierIsTemporary: true,
      paymentStatus: "PARTIAL",
    });
    render(page());
    await screen.findByRole("heading", { name: "PUR-202612-001" });

    expect(screen.queryByRole("button", { name: /Bayar Utang/i })).not.toBeInTheDocument();
    expect(screen.queryByRole("link", { name: /Lihat utang supplier ini/i })).not.toBeInTheDocument();
  });

  it("pembelian lunas tanpa tombol Bayar Utang", async () => {
    mocks.getPurchase.mockResolvedValue({
      ...detail,
      paymentStatus: "PAID",
      paidTotal: "471976",
      remaining: "0",
    });
    render(page());
    await screen.findByRole("heading", { name: "PUR-202612-001" });

    expect(screen.queryByRole("button", { name: /Bayar Utang/i })).not.toBeInTheDocument();
  });

  it("pembelian PAID, belum pernah diretur, tanpa sisa utang: tombol Retur ke Supplier aktif", async () => {
    mocks.getPurchase.mockResolvedValue({
      ...detail,
      paymentStatus: "PAID",
      paidTotal: "471976",
      returnedTotal: "0",
      remaining: "0",
      returnStatus: "NONE",
    });
    render(page());
    await screen.findByRole("heading", { name: "PUR-202612-001" });

    const link = screen.getByRole("link", { name: /Retur ke Supplier/i });
    expect(link).toHaveAttribute("href", "/pembelian/pur-1/retur");
    expect(link).not.toHaveAttribute("aria-disabled", "true");
    expect(link.className).not.toMatch(/pointer-events-none/);
    expect(screen.queryByText(/Semua barang sudah diretur/)).not.toBeInTheDocument();
  });

  it("pembelian dengan utang tersisa dan belum ada retur: tombol Retur ke Supplier aktif", async () => {
    mocks.getPurchase.mockResolvedValue({
      ...detail,
      paymentStatus: "PARTIAL",
      paidTotal: "100000",
      returnedTotal: "0",
      remaining: "371976",
      returnStatus: "NONE",
    });
    render(page());
    await screen.findByRole("heading", { name: "PUR-202612-001" });

    const link = screen.getByRole("link", { name: /Retur ke Supplier/i });
    expect(link).toHaveAttribute("href", "/pembelian/pur-1/retur");
    expect(link).not.toHaveAttribute("aria-disabled", "true");
    expect(link.className).not.toMatch(/pointer-events-none/);
  });

  it("pembelian dengan retur sebagian: tombol Retur ke Supplier aktif", async () => {
    mocks.getPurchase.mockResolvedValue({
      ...detail,
      paymentStatus: "PARTIAL",
      paidTotal: "100000",
      returnedTotal: "100000",
      remaining: "271976",
      returnStatus: "PARTIAL",
    });
    render(page());
    await screen.findByRole("heading", { name: "PUR-202612-001" });

    const link = screen.getByRole("link", { name: /Retur ke Supplier/i });
    expect(link).toHaveAttribute("href", "/pembelian/pur-1/retur");
    expect(link).not.toHaveAttribute("aria-disabled", "true");
    expect(screen.getByText("Retur Sebagian")).toBeInTheDocument();
  });

  it("OWNER: tombol Retur ke Supplier nonaktif dengan alasan hanya Admin", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
    mocks.getPurchase.mockResolvedValue({
      ...detail,
      paymentStatus: "PAID",
      paidTotal: "471976",
      returnedTotal: "0",
      remaining: "0",
      returnStatus: "NONE",
    });
    render(page());
    await screen.findByRole("heading", { name: "PUR-202612-001" });

    expect(
      screen.queryByRole("link", { name: /Retur ke Supplier/i }),
    ).not.toBeInTheDocument();
    const button = screen.getByRole("button", { name: /Retur ke Supplier/i });
    expect(button).toBeDisabled();
    expect(button).toHaveAttribute("aria-disabled", "true");
    expect(button).toHaveAttribute(
      "title",
      "Hanya Admin yang dapat membuat retur supplier.",
    );
    expect(
      screen.getByText("Hanya Admin yang dapat membuat retur supplier."),
    ).toBeInTheDocument();
  });

  it("pembelian dengan retur penuh: tombol Retur ke Supplier nonaktif dengan alasan", async () => {
    mocks.getPurchase.mockResolvedValue({
      ...detail,
      paymentStatus: "PAID",
      paidTotal: "471976",
      returnedTotal: "471976",
      remaining: "0",
      returnStatus: "FULL",
    });
    render(page());
    await screen.findByRole("heading", { name: "PUR-202612-001" });

    expect(
      screen.queryByRole("link", { name: /Retur ke Supplier/i }),
    ).not.toBeInTheDocument();
    const button = screen.getByRole("button", { name: /Retur ke Supplier/i });
    expect(button).toBeDisabled();
    expect(button).toHaveAttribute("aria-disabled", "true");
    expect(button).toHaveAttribute("title", "Semua barang sudah diretur.");
    expect(screen.getByText("Semua barang sudah diretur.")).toBeInTheDocument();
    expect(screen.getByText("Retur Penuh")).toBeInTheDocument();
  });

  it("pembelian supplier sementara: tombol Retur ke Supplier nonaktif dengan alasan", async () => {
    mocks.getPurchase.mockResolvedValue({
      ...detail,
      supplierId: null,
      supplierName: "Toko Sumber",
      supplierIsTemporary: true,
      returnedTotal: "0",
      remaining: "371976",
      returnStatus: "NONE",
    });
    render(page());
    await screen.findByRole("heading", { name: "PUR-202612-001" });

    expect(
      screen.queryByRole("link", { name: /Retur ke Supplier/i }),
    ).not.toBeInTheDocument();
    const button = screen.getByRole("button", { name: /Retur ke Supplier/i });
    expect(button).toBeDisabled();
    expect(button).toHaveAttribute("aria-disabled", "true");
    expect(button).toHaveAttribute(
      "title",
      "Pembelian supplier sementara tidak dapat diretur.",
    );
  });
});
