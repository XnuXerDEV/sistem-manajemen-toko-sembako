import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { StockRequestsPage } from "./StockRequestsPage";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  listProductMaster: vi.fn(),
  listStockSummary: vi.fn(),
  listStockTransferRequests: vi.fn(),
  createStockTransferRequest: vi.fn(),
  rejectStockTransferRequest: vi.fn(),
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
vi.mock("../services/productService", () => ({
  ProductServiceError: class ProductServiceError extends Error {
    code?: string;
    constructor(message: string, code?: string) {
      super(message);
      this.name = "ProductServiceError";
      this.code = code;
    }
  },
  listProductMaster: mocks.listProductMaster,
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
  listStockTransferRequests: mocks.listStockTransferRequests,
  createStockTransferRequest: mocks.createStockTransferRequest,
  rejectStockTransferRequest: mocks.rejectStockTransferRequest,
  newIdempotencyKey: mocks.newIdempotencyKey,
}));

const product = {
  id: "product-1",
  sku: "SKU-001",
  name: "Beras Pulen",
  category_id: "cat-1",
  base_unit_id: "unit-kg",
  purchase_unit_id: "unit-kg",
  sale_unit_id: "unit-kg",
  min_stock: "5",
  is_active: true,
  normal_price: null,
  reference_cost: null,
  price_below_cost: false,
};

const pendingRequest = {
  requestId: "req-1",
  requestNumber: "REQ-202612-001",
  requestedBy: "cashier-1",
  requestedByName: "Kasir Satu",
  note: "untuk rak",
  status: "PENDING",
  decisionReason: null,
  decidedBy: null,
  decidedByName: null,
  decidedAt: null,
  transferId: null,
  transferDocNumber: null,
  createdAt: "2026-12-14T01:00:00Z",
  itemCount: 1,
  items: [
    { productId: "product-1", productName: "Beras Pulen", sku: "SKU-001", quantity: "2", unitCode: "kg", unitName: "Kilogram" },
  ],
};

const approvedRequest = {
  ...pendingRequest,
  requestId: "req-2",
  requestNumber: "REQ-202612-002",
  status: "APPROVED",
  transferId: "transfer-9",
  transferDocNumber: "TRF-202612-009",
};

const rejectedRequest = {
  ...pendingRequest,
  requestId: "req-3",
  requestNumber: "REQ-202612-003",
  status: "REJECTED",
  decisionReason: "stok gudang kosong",
};

function listResult(items: unknown[]) {
  return {
    items,
    total: items.length,
    counts: { all: items.length, pending: 1, approved: 1, rejected: 1 },
    limit: 50,
    offset: 0,
  };
}

function page() {
  return (
    <MemoryRouter>
      <StockRequestsPage />
    </MemoryRouter>
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  let keyCounter = 0;
  mocks.newIdempotencyKey.mockImplementation(() => `key-${++keyCounter}`);
  mocks.useAuth.mockReturnValue({ user: { role: "CASHIER" } });
  mocks.listProductMaster.mockResolvedValue({ items: [product], total: 1, limit: 10, offset: 0 });
  mocks.listStockSummary.mockResolvedValue({
    items: [
      {
        productId: "product-1",
        sku: "SKU-001",
        name: "Beras Pulen",
        baseUnitId: "unit-kg",
        baseUnitCode: "kg",
        baseUnitName: "Kilogram",
        minStock: "5",
        warehouseQty: "9",
        storeQty: "1",
        totalQty: "10",
        inventoryValue: null,
        isLow: false,
        isOut: false,
        hasExpiring: false,
        nearestExpiry: null,
        status: "OK",
      },
    ],
    total: 1,
    counts: { all: 1, low: 0, expiring: 0, out: 0 },
    limit: 10,
    offset: 0,
  });
  mocks.listStockTransferRequests.mockResolvedValue(
    listResult([pendingRequest, approvedRequest, rejectedRequest]),
  );
  mocks.createStockTransferRequest.mockResolvedValue({
    requestId: "req-new",
    requestNumber: "REQ-202612-010",
    status: "PENDING",
    note: null,
    items: [{ productId: "product-1", quantity: "2" }],
    itemCount: 1,
    idempotencyKey: "key-1",
  });
  mocks.rejectStockTransferRequest.mockResolvedValue({
    requestId: "req-1",
    requestNumber: "REQ-202612-001",
    status: "REJECTED",
    decisionReason: "stok gudang kosong",
    decidedBy: "admin-1",
    decidedAt: "2026-12-14T03:00:00Z",
  });
});

describe("StockRequestsPage", () => {
  it("kasir mengajukan permintaan tanpa HPP/batch dan melihat status miliknya", async () => {
    const user = userEvent.setup();
    const { container } = render(page());
    await screen.findByRole("heading", { name: "Permintaan Saya" });

    await user.type(screen.getByLabelText("Produk"), "Beras");
    await waitFor(() =>
      expect(mocks.listStockSummary).toHaveBeenCalledWith(
        expect.objectContaining({ search: "Beras", limit: 10, offset: 0 }),
      ),
    );
    await user.click(await screen.findByRole("button", { name: /Beras Pulen/ }));
    expect(await screen.findByText(/Stok di Gudang: 9 kg/)).toBeInTheDocument();
    expect(mocks.listProductMaster).not.toHaveBeenCalled();
    expect(screen.getByRole("button", { name: "Ganti" })).toBeInTheDocument();
    await user.type(screen.getByLabelText(/^Kuantitas/), "2");
    await user.click(screen.getByRole("button", { name: "Ajukan permintaan" }));

    await waitFor(() => expect(mocks.createStockTransferRequest).toHaveBeenCalledTimes(1));
    expect(mocks.createStockTransferRequest).toHaveBeenCalledWith({
      items: [{ productId: "product-1", quantity: "2" }],
      note: null,
      idempotencyKey: "key-1",
    });
    expect(await screen.findByText(/REQ-202612-010/)).toBeInTheDocument();

    expect(container.textContent).not.toMatch(/Rp|HPP|B-0\d{3}/);
    expect(screen.getAllByText("Menunggu").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Disetujui").length).toBeGreaterThan(0);
    expect(screen.getAllByText(/stok gudang kosong/).length).toBeGreaterThan(0);
    expect(screen.getAllByText(/TRF-202612-009/).length).toBeGreaterThan(0);
    expect(screen.queryByRole("button", { name: /Tolak/i })).not.toBeInTheDocument();
    expect(screen.queryByRole("link", { name: /TRF-202612-009/ })).not.toBeInTheDocument();
  });

  it("admin melihat Setujui dan Tolak(fungsional dengan modal alasan)", async () => {
    const user = userEvent.setup();
    mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
    render(page());
    await screen.findByRole("heading", { name: "Permintaan Pemindahan" });

    expect(await screen.findByText(/Menunggu \(1\)/)).toBeInTheDocument();
    const approveLink = screen.getByRole("link", { name: /Setujui/i });
    expect(approveLink).toHaveAttribute("href", "/stok/pindah?permintaan=req-1");

    await user.click(screen.getByRole("button", { name: /Tolak/i }));
    await user.type(screen.getByLabelText("Alasan penolakan"), "stok gudang kosong");
    await user.click(screen.getByRole("button", { name: "Ya, tolak" }));

    await waitFor(() =>
      expect(mocks.rejectStockTransferRequest).toHaveBeenCalledWith({
        requestId: "req-1",
        reason: "stok gudang kosong",
      }),
    );
  });

  it("owner hanya membaca: tanpa Setujui/Tolak", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
    render(page());
    await screen.findByRole("heading", { name: "Permintaan Pemindahan" });

    expect(await screen.findAllByText("REQ-202612-001")).not.toHaveLength(0);
    expect(screen.queryByRole("link", { name: /Setujui/i })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /Tolak/i })).not.toBeInTheDocument();
    expect(screen.queryByLabelText("Produk")).not.toBeInTheDocument();
  });

  it("kasir mengetik tanpa memilih lalu mengajukan diberi pesan pilih dari daftar saran", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "Permintaan Saya" });

    await user.type(screen.getByLabelText("Produk"), "Beras");
    await screen.findByRole("button", { name: /Beras Pulen/ });
    await user.type(screen.getByLabelText(/^Kuantitas/), "1");
    await user.click(screen.getByRole("button", { name: "Ajukan permintaan" }));

    expect(await screen.findByText("Pilih produk dari daftar saran.")).toBeInTheDocument();
    expect(mocks.createStockTransferRequest).not.toHaveBeenCalled();
    expect(mocks.listProductMaster).not.toHaveBeenCalled();
  });

  it("kasir memilih saran dengan keyboard (panah + Enter)", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "Permintaan Saya" });

    await user.type(screen.getByLabelText("Produk"), "Beras");
    await screen.findByRole("option", { name: /Beras Pulen/ });
    await user.keyboard("{ArrowDown}{Enter}");

    expect(await screen.findByRole("button", { name: "Ganti" })).toBeInTheDocument();
    expect(screen.getByText(/Satuan Kilogram/)).toBeInTheDocument();
  });

  it("hasil saran kosong menampilkan Produk tidak ditemukan", async () => {
    const user = userEvent.setup();
    mocks.listStockSummary.mockResolvedValue({
      items: [],
      total: 0,
      counts: { all: 0, low: 0, expiring: 0, out: 0 },
      limit: 10,
      offset: 0,
    });
    render(page());
    await screen.findByRole("heading", { name: "Permintaan Saya" });

    await user.type(screen.getByLabelText("Produk"), "zzzz");

    expect(await screen.findByText("Produk tidak ditemukan")).toBeInTheDocument();
  });

  it("galat saran menampilkan pesan nyata dengan tombol coba lagi yang berhasil", async () => {
    const user = userEvent.setup();
    const { StockServiceError } = await import("../services/stockService");
    mocks.listStockSummary.mockRejectedValueOnce(
      new StockServiceError("Jaringan putus sesaat.", "NETWORK"),
    );
    render(page());
    await screen.findByRole("heading", { name: "Permintaan Saya" });

    await user.type(screen.getByLabelText("Produk"), "Beras");

    expect(await screen.findByText(/Jaringan putus sesaat/)).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Coba lagi" }));
    expect(await screen.findByRole("button", { name: /Beras Pulen/ })).toBeInTheDocument();
  });
});
