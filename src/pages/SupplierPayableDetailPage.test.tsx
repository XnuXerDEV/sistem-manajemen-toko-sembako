import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { SupplierPayableDetailPage } from "./SupplierPayableDetailPage";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  listSupplierPayables: vi.fn(),
  listSupplierPayableSummary: vi.fn(),
  listSupplierPayments: vi.fn(),
  allocateSupplierPayment: vi.fn(),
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
  listSupplierPayables: mocks.listSupplierPayables,
  listSupplierPayableSummary: mocks.listSupplierPayableSummary,
  listSupplierPayments: mocks.listSupplierPayments,
  allocateSupplierPayment: mocks.allocateSupplierPayment,
  newIdempotencyKey: mocks.newIdempotencyKey,
}));

const payable = (doc: string, remaining: string, date: string) => ({
  purchaseId: `pur-${doc}`,
  docNumber: doc,
  purchaseDate: date,
  supplierInvoice: null,
  total: "20000",
  paidTotal: String(Number("20000") - Number(remaining)),
  remaining,
  paymentStatus: "UNPAID",
});

const openItems = [
  payable("PUR-202612-001", "6000", "2026-11-25"),
  payable("PUR-202612-002", "15000", "2026-12-05"),
  payable("PUR-202612-003", "9000", "2026-12-10"),
];

function page() {
  return (
    <MemoryRouter initialEntries={["/pembelian/utang/sup-1"]}>
      <Routes>
        <Route path="/pembelian/utang/:supplierId" element={<SupplierPayableDetailPage />} />
      </Routes>
    </MemoryRouter>
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  let keyCounter = 0;
  mocks.newIdempotencyKey.mockImplementation(() => `key-${++keyCounter}`);
  mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
  mocks.listSupplierPayables.mockResolvedValue({
    items: openItems,
    total: 3,
    summary: { totalOutstanding: "30000", openPurchaseCount: 3 },
    limit: 50,
    offset: 0,
  });
  mocks.listSupplierPayableSummary.mockResolvedValue({
    items: [
      {
        supplierId: "sup-1",
        supplierName: "Supplier A",
        openPurchaseCount: 3,
        purchaseCount: 4,
        totalPurchaseAmount: "54000",
        totalPaid: "24000",
        totalOutstanding: "30000",
        oldestOpenDate: "2026-11-25",
      },
    ],
    total: 1,
    totals: { totalOutstanding: "30000", openPurchaseCount: 3 },
    limit: 200,
    offset: 0,
  });
  mocks.listSupplierPayments.mockResolvedValue({
    items: [
      {
        paymentId: "pay-1",
        purchaseId: "pur-PUR-202612-001",
        docNumber: "PUR-202612-001",
        supplierId: "sup-1",
        supplierName: "Supplier A",
        supplierIsTemporary: false,
        amount: "4000",
        method: "TRANSFER",
        paidAt: "2026-12-01T02:00:00Z",
        note: null,
        createdBy: "admin-1",
        createdByName: "Admin",
        paymentGroupId: "group-1",
      },
    ],
    total: 1,
    limit: 50,
    offset: 0,
  });
  mocks.allocateSupplierPayment.mockResolvedValue({
    paymentGroupId: "group-new",
    supplierId: "sup-1",
    amount: "20000",
    method: "TRANSFER",
    note: null,
    allocations: [
      {
        paymentId: "pay-a",
        purchaseId: "pur-PUR-202612-001",
        docNumber: "PUR-202612-001",
        purchaseDate: "2026-11-25",
        amount: "6000",
        paidTotal: "10000",
        remaining: "0",
        paymentStatus: "PAID",
      },
      {
        paymentId: "pay-b",
        purchaseId: "pur-PUR-202612-002",
        docNumber: "PUR-202612-002",
        purchaseDate: "2026-12-05",
        amount: "14000",
        paidTotal: "14000",
        remaining: "1000",
        paymentStatus: "PARTIAL",
      },
    ],
    purchaseCount: 2,
    totalOutstandingBefore: "30000",
    remainingTotalAfter: "10000",
    idempotencyKey: "key-1",
  });
});

describe("SupplierPayableDetailPage", () => {
  it("pratinjau alokasi tertua dulu berlabel perkiraan, lalu bayar sukses dari respons RPC", async () => {
    const user = userEvent.setup();
    const { container } = render(page());

    expect(await screen.findByRole("heading", { name: "Supplier A" })).toBeInTheDocument();
    // Urutan tertua dulu pada daftar (doc tertua tampil).
    expect(screen.getAllByText("PUR-202612-001").length).toBeGreaterThan(0);
    expect(screen.getAllByText(/Bayar sekaligus/i).length).toBeGreaterThan(0);

    await user.type(screen.getByLabelText(/Jumlah bayar/), "20000");

    expect(await screen.findByText(/Perkiraan alokasi \(hasil resmi dari sistem\)/i)).toBeInTheDocument();
    expect(container.textContent).toContain("PUR-202612-001 lunas Rp6.000");
    expect(container.textContent).toContain("PUR-202612-002 sebagian Rp14.000");
    expect(container.textContent).toContain("PUR-202612-003 tidak tersentuh");

    await user.click(screen.getByRole("button", { name: "Bayar Sekaligus" }));
    await user.click(await screen.findByRole("button", { name: /Ya, bayar sekaligus/i }));

    await waitFor(() => expect(mocks.allocateSupplierPayment).toHaveBeenCalledTimes(1));
    expect(mocks.allocateSupplierPayment).toHaveBeenCalledWith({
      supplierId: "sup-1",
      amount: "20000",
      method: "CASH",
      note: null,
      idempotencyKey: "key-1",
    });
    expect(await screen.findByText(/Pembayaran sekaligus tersimpan/i)).toBeInTheDocument();
    expect(screen.getAllByText(/Sisa total utang supplier: Rp10\.000/).length).toBeGreaterThan(0);
  });

  it("jumlah melebihi total utang ditolak di klien tanpa memanggil RPC alokasi", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "Supplier A" });

    await user.type(screen.getByLabelText(/Jumlah bayar/), "30001");
    await user.click(screen.getByRole("button", { name: "Bayar Sekaligus" }));

    expect(await screen.findByText(/melebihi total utang/i)).toBeInTheDocument();
    expect(mocks.allocateSupplierPayment).not.toHaveBeenCalled();
  });

  it("tombol Lunasi semua mengisi jumlah sebesar total utang", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "Supplier A" });

    await user.click(screen.getByRole("button", { name: /Lunasi semua/i }));

    expect(screen.getByLabelText(/Jumlah bayar/)).toHaveValue("30000");
  });

  it("OWNER tanpa panel bayar", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
    render(page());
    await screen.findByRole("heading", { name: "Supplier A" });

    expect(screen.queryByRole("button", { name: "Bayar Sekaligus" })).not.toBeInTheDocument();
    expect(screen.queryByLabelText(/Jumlah bayar/)).not.toBeInTheDocument();
  });

  it("memakai ulang kunci idempotensi saat coba lagi sesudah galat alokasi", async () => {
    const user = userEvent.setup();
    const { PurchaseServiceError } = await import("../services/purchaseService");
    mocks.allocateSupplierPayment
      .mockRejectedValueOnce(new PurchaseServiceError("Jumlah bayar melebihi total utang supplier.", "MD02", { total_outstanding: "30000" }))
      .mockResolvedValueOnce({
        paymentGroupId: "group-new",
        supplierId: "sup-1",
        amount: "1000",
        method: "CASH",
        note: null,
        allocations: [],
        purchaseCount: 1,
        totalOutstandingBefore: "30000",
        remainingTotalAfter: "29000",
        idempotencyKey: "key-1",
      });
    render(page());
    await screen.findByRole("heading", { name: "Supplier A" });
    await user.type(screen.getByLabelText(/Jumlah bayar/), "1000");

    await user.click(screen.getByRole("button", { name: "Bayar Sekaligus" }));
    await user.click(await screen.findByRole("button", { name: /Ya, bayar sekaligus/i }));
    expect(await screen.findByText(/Total utang supplier saat ini Rp30\.000/i)).toBeInTheDocument();

    await user.click(screen.getByRole("button", { name: "Bayar Sekaligus" }));
    await user.click(await screen.findByRole("button", { name: /Ya, bayar sekaligus/i }));
    await waitFor(() => expect(mocks.allocateSupplierPayment).toHaveBeenCalledTimes(2));
    expect(mocks.allocateSupplierPayment.mock.calls[0]?.[0]?.idempotencyKey).toBe("key-1");
    expect(mocks.allocateSupplierPayment.mock.calls[1]?.[0]?.idempotencyKey).toBe("key-1");
  });
});
