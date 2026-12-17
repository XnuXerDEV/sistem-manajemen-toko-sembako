import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { StockOpeningPage } from "./StockOpeningPage";

const mocks = vi.hoisted(() => ({
  getProductLookups: vi.fn(),
  listProductMaster: vi.fn(),
  recordStockOpening: vi.fn(),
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
  recordStockOpening: mocks.recordStockOpening,
  newIdempotencyKey: mocks.newIdempotencyKey,
}));

const kgUnitProduct = {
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
};

function page() {
  return (
    <MemoryRouter>
      <StockOpeningPage />
    </MemoryRouter>
  );
}

async function fillFirstRow(user: ReturnType<typeof userEvent.setup>) {
  const search = screen.getByLabelText("Produk");
  await user.type(search, "Beras");
  const option = await screen.findByRole("button", { name: /Beras Pulen/ });
  await user.click(option);
  await user.type(screen.getByLabelText(/^Kuantitas/), "12.5");
  await user.type(screen.getByLabelText(/HPP per satuan dasar/), "10000");
}

beforeEach(() => {
  vi.clearAllMocks();
  let keyCounter = 0;
  mocks.newIdempotencyKey.mockImplementation(() => `key-${++keyCounter}`);
  mocks.getProductLookups.mockResolvedValue({
    categories: [],
    units: [
      { id: "unit-kg", code: "kg", name: "Kilogram", allow_fraction: true, is_active: true },
      { id: "unit-pcs", code: "pcs", name: "Pcs", allow_fraction: false, is_active: true },
    ],
  });
  mocks.listProductMaster.mockResolvedValue({
    items: [kgUnitProduct],
    total: 1,
    limit: 10,
    offset: 0,
  });
  mocks.recordStockOpening.mockResolvedValue({
    batchCount: 1,
    totalValue: "125000",
    items: [
      {
        batchId: "batch-1",
        batchCode: "B-0001",
        productId: "product-1",
        locationId: "loc-wh",
        locationCode: "WAREHOUSE",
        quantity: "12.5",
        unitCost: "10000",
        value: "125000",
        receivedAt: "2026-12-14T01:00:00Z",
        expiresAt: null,
      },
    ],
    idempotencyKey: "key-1",
  });
});

describe("StockOpeningPage", () => {
  it("memvalidasi baris kosong sebelum memanggil RPC", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "Catat Stok Awal" });

    await user.click(screen.getByRole("button", { name: "Simpan stok awal" }));

    expect(await screen.findByText(/Pilih produk aktif/i)).toBeInTheDocument();
    expect(mocks.recordStockOpening).not.toHaveBeenCalled();
  });

  it("mengirim satu panggilan RPC dengan item sesuai parameter dan menampilkan ringkasan sukses", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "Catat Stok Awal" });
    await fillFirstRow(user);

    expect(screen.getByText(/125\.000/)).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Simpan stok awal" }));

    await waitFor(() =>
      expect(mocks.recordStockOpening).toHaveBeenCalledTimes(1),
    );
    expect(mocks.recordStockOpening).toHaveBeenCalledWith({
      items: [
        {
          productId: "product-1",
          locationCode: "WAREHOUSE",
          quantity: "12.5",
          unitCost: "10000",
        },
      ],
      idempotencyKey: "key-1",
    });
    expect(await screen.findByText(/Stok awal tercatat/i)).toBeInTheDocument();
    expect(screen.getByRole("link", { name: /Lihat daftar stok/i })).toHaveAttribute(
      "href",
      "/stok",
    );
  });

  it("memakai ulang kunci idempotensi yang sama saat mencoba lagi setelah galat, lalu membuat baru sesudah sukses", async () => {
    const user = userEvent.setup();
    const { StockServiceError } = await import("../services/stockService");
    mocks.recordStockOpening
      .mockRejectedValueOnce(new StockServiceError("Kuantitas tidak valid.", "MD02"))
      .mockResolvedValueOnce({
        batchCount: 1,
        totalValue: "125000",
        items: [],
        idempotencyKey: "key-1",
      });
    render(page());
    await screen.findByRole("heading", { name: "Catat Stok Awal" });
    await fillFirstRow(user);

    await user.click(screen.getByRole("button", { name: "Simpan stok awal" }));
    expect(await screen.findByText(/Kuantitas tidak valid/i)).toBeInTheDocument();
    const firstKey = mocks.recordStockOpening.mock.calls[0]?.[0]?.idempotencyKey;

    await user.click(screen.getByRole("button", { name: "Simpan stok awal" }));
    await waitFor(() => expect(mocks.recordStockOpening).toHaveBeenCalledTimes(2));
    const secondKey = mocks.recordStockOpening.mock.calls[1]?.[0]?.idempotencyKey;
    expect(secondKey).toBe(firstKey);
    expect(firstKey).toBe("key-1");
    expect(await screen.findByText(/Stok awal tercatat/i)).toBeInTheDocument();
  });

  it("kedaluwarsa diketik DD-MM-YYYY dan terkirim sebagai ISO ke RPC", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "Catat Stok Awal" });
    await fillFirstRow(user);

    const expiry = screen.getByLabelText(/Tanggal kedaluwarsa/);
    await user.type(expiry, "31122027");
    expect(expiry).toHaveValue("31-12-2027");

    await user.click(screen.getByRole("button", { name: "Simpan stok awal" }));
    await waitFor(() => expect(mocks.recordStockOpening).toHaveBeenCalledTimes(1));
    const arg = mocks.recordStockOpening.mock.calls[0]?.[0] as {
      items: { expiresAt?: string }[];
    };
    expect(arg.items[0]?.expiresAt).toBe("2027-12-31");
  });
});
