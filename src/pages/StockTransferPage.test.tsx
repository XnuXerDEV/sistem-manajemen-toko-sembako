import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { StockTransferPage } from "./StockTransferPage";

const mocks = vi.hoisted(() => ({
  getProduct: vi.fn(),
  getProductLookups: vi.fn(),
  listProductMaster: vi.fn(),
  previewStockTransfer: vi.fn(),
  createStockTransfer: vi.fn(),
  listStockTransferRequests: vi.fn(),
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
  getProductLookups: mocks.getProductLookups,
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
  previewStockTransfer: mocks.previewStockTransfer,
  createStockTransfer: mocks.createStockTransfer,
  listStockTransferRequests: mocks.listStockTransferRequests,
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

const previewOk = {
  direction: "WAREHOUSE_TO_STORE",
  fromLocationCode: "WAREHOUSE",
  toLocationCode: "STORE",
  items: [
    {
      productId: "product-1",
      productName: "Beras Pulen",
      sku: "SKU-001",
      quantity: "3",
      available: "10",
      unitCode: "kg",
      unitName: "Kilogram",
      allocations: [
        {
          batchId: "batch-1",
          batchCode: "B-0001",
          quantity: "3",
          unitCost: "10000",
          receivedAt: "2026-12-01T01:00:00Z",
          expiresAt: null,
        },
      ],
      error: null,
    },
  ],
};

function page(path = "/stok/pindah") {
  return (
    <MemoryRouter initialEntries={[path]}>
      <Routes>
        <Route path="/stok/pindah" element={<StockTransferPage />} />
      </Routes>
    </MemoryRouter>
  );
}

async function fillRow(user: ReturnType<typeof userEvent.setup>, qty = "3") {
  await user.type(screen.getByLabelText("Produk"), "Beras");
  await user.click(await screen.findByRole("button", { name: /Beras Pulen/ }));
  await user.type(screen.getByLabelText(/^Kuantitas/), qty);
}

beforeEach(() => {
  vi.clearAllMocks();
  let keyCounter = 0;
  mocks.newIdempotencyKey.mockImplementation(() => `key-${++keyCounter}`);
  mocks.getProductLookups.mockResolvedValue({
    categories: [],
    units: [{ id: "unit-kg", code: "kg", name: "Kilogram", allow_fraction: true, is_active: true }],
  });
  mocks.listProductMaster.mockResolvedValue({ items: [product], total: 1, limit: 10, offset: 0 });
  mocks.getProduct.mockResolvedValue(product);
  mocks.previewStockTransfer.mockResolvedValue(previewOk);
  mocks.createStockTransfer.mockResolvedValue({
    transferId: "transfer-1",
    docNumber: "TRF-202612-001",
    direction: "WAREHOUSE_TO_STORE",
    fromLocationCode: "WAREHOUSE",
    toLocationCode: "STORE",
    requestId: null,
    note: null,
    items: [
      {
        transferItemId: "ti-1",
        productId: "product-1",
        quantity: "3",
        allocations: [
          { batchId: "batch-1", batchCode: "B-0001", quantity: "3", unitCost: "10000", receivedAt: "2026-12-01T01:00:00Z" },
        ],
      },
    ],
    itemCount: 1,
    idempotencyKey: "key-1",
  });
  mocks.listStockTransferRequests.mockResolvedValue({ items: [], total: 0, counts: { all: 0, pending: 0, approved: 0, rejected: 0 }, limit: 200, offset: 0 });
});

describe("StockTransferPage", () => {
  it("preview menampilkan alokasi FIFO dan simpan sukses menampilkan nomor TRF", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "Pindahkan Stok" });
    await fillRow(user);

    expect(screen.getByRole("button", { name: "Simpan pemindahan" })).toBeDisabled();
    await user.click(screen.getByRole("button", { name: "Periksa" }));

    expect(await screen.findByText(/B-0001/)).toBeInTheDocument();
    expect(screen.getAllByText(/10\.000/).length).toBeGreaterThan(0);
    expect(mocks.previewStockTransfer).toHaveBeenCalledWith({
      direction: "WAREHOUSE_TO_STORE",
      items: [{ productId: "product-1", quantity: "3" }],
    });

    await user.click(screen.getByRole("button", { name: "Simpan pemindahan" }));
    await waitFor(() => expect(mocks.createStockTransfer).toHaveBeenCalledTimes(1));
    expect(mocks.createStockTransfer).toHaveBeenCalledWith(
      expect.objectContaining({ idempotencyKey: "key-1", requestId: null }),
    );
    expect(await screen.findByText(/TRF-202612-001/)).toBeInTheDocument();
    expect(screen.getByRole("link", { name: /Lihat detail/i })).toHaveAttribute(
      "href",
      "/stok/pindah/riwayat/transfer-1",
    );
  });

  it("galat STK02 per produk ditampilkan dan menonaktifkan Simpan", async () => {
    const user = userEvent.setup();
    mocks.previewStockTransfer.mockResolvedValue({
      ...previewOk,
      items: [
        {
          ...previewOk.items[0],
          available: "2",
          allocations: [],
          error: { code: "STK02", message: "Stok di Gudang tidak cukup. Tersedia 2 kg.", available: "2" },
        },
      ],
    });
    render(page());
    await screen.findByRole("heading", { name: "Pindahkan Stok" });
    await fillRow(user, "5");

    await user.click(screen.getByRole("button", { name: "Periksa" }));

    expect(await screen.findByText(/Stok di Gudang tidak cukup\. Tersedia 2 kg\./i)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Simpan pemindahan" })).toBeDisabled();
  });

  it("mengedit isian sesudah preview membuat preview kedaluwarsa", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "Pindahkan Stok" });
    await fillRow(user);
    await user.click(screen.getByRole("button", { name: "Periksa" }));
    await screen.findByText(/B-0001/);
    expect(screen.getByRole("button", { name: "Simpan pemindahan" })).toBeEnabled();

    await user.clear(screen.getByLabelText(/^Kuantitas/));
    await user.type(screen.getByLabelText(/^Kuantitas/), "4");

    expect(await screen.findByText(/Klik Periksa lagi/i)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Simpan pemindahan" })).toBeDisabled();
  });

  it("memakai ulang kunci idempotensi saat coba lagi sesudah galat simpan", async () => {
    const user = userEvent.setup();
    const { StockServiceError } = await import("../services/stockService");
    mocks.createStockTransfer
      .mockRejectedValueOnce(new StockServiceError("Stok tidak cukup.", "STK02"))
      .mockResolvedValueOnce({
        transferId: "transfer-1",
        docNumber: "TRF-202612-001",
        direction: "WAREHOUSE_TO_STORE",
        fromLocationCode: "WAREHOUSE",
        toLocationCode: "STORE",
        requestId: null,
        note: null,
        items: [],
        itemCount: 1,
        idempotencyKey: "key-1",
      });
    render(page());
    await screen.findByRole("heading", { name: "Pindahkan Stok" });
    await fillRow(user);
    await user.click(screen.getByRole("button", { name: "Periksa" }));
    await screen.findByText(/B-0001/);

    await user.click(screen.getByRole("button", { name: "Simpan pemindahan" }));
    expect(await screen.findByText(/Stok tidak cukup/i)).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Simpan pemindahan" }));

    await waitFor(() => expect(mocks.createStockTransfer).toHaveBeenCalledTimes(2));
    expect(mocks.createStockTransfer.mock.calls[0]?.[0]?.idempotencyKey).toBe("key-1");
    expect(mocks.createStockTransfer.mock.calls[1]?.[0]?.idempotencyKey).toBe("key-1");
  });

  it("mode permintaan mengisi baris, mengunci arah, dan mengirim p_request_id", async () => {
    const user = userEvent.setup();
    mocks.listStockTransferRequests.mockResolvedValue({
      items: [
        {
          requestId: "req-1",
          requestNumber: "REQ-202612-001",
          requestedBy: "cashier-1",
          requestedByName: "Kasir",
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
            { productId: "product-1", productName: "Beras Pulen", sku: "SKU-001", quantity: "3", unitCode: "kg", unitName: "Kilogram" },
          ],
        },
      ],
      total: 1,
      counts: { all: 1, pending: 1, approved: 0, rejected: 0 },
      limit: 200,
      offset: 0,
    });
    render(page("/stok/pindah?permintaan=req-1"));
    await screen.findByRole("heading", { name: "Pindahkan Stok" });

    expect(await screen.findByDisplayValue("Beras Pulen")).toBeInTheDocument();
    const gudangRadio = screen.getByLabelText(/Gudang ke Toko/);
    expect(gudangRadio).toBeChecked();
    expect(gudangRadio).toBeDisabled();
    expect(screen.getByLabelText(/Catatan/)).toHaveValue("untuk rak");

    await user.click(screen.getByRole("button", { name: "Periksa" }));
    await screen.findByText(/B-0001/);
    await user.click(screen.getByRole("button", { name: "Simpan pemindahan" }));

    await waitFor(() => expect(mocks.createStockTransfer).toHaveBeenCalledTimes(1));
    expect(mocks.createStockTransfer).toHaveBeenCalledWith(
      expect.objectContaining({ requestId: "req-1", direction: "WAREHOUSE_TO_STORE" }),
    );
  });
});
