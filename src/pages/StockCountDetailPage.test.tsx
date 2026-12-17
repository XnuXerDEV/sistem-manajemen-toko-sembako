import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { StockCountDetailPage } from "./StockCountDetailPage";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  getProduct: vi.fn(),
  getProductLookups: vi.fn(),
  getStockCount: vi.fn(),
  saveStockCount: vi.fn(),
  approveStockCount: vi.fn(),
  cancelStockCount: vi.fn(),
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
  getProduct: mocks.getProduct,
  getProductLookups: mocks.getProductLookups,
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
  getStockCount: mocks.getStockCount,
  saveStockCount: mocks.saveStockCount,
  approveStockCount: mocks.approveStockCount,
  cancelStockCount: mocks.cancelStockCount,
  newIdempotencyKey: mocks.newIdempotencyKey,
}));

const item = (over: Record<string, unknown>) => ({
  itemId: "item-1",
  batchId: "batch-1",
  batchCode: "B-0001",
  productId: "product-1",
  productName: "Beras Pulen",
  sku: "SKU-001",
  unitCode: "kg",
  unitName: "Kilogram",
  batchStatus: "AVAILABLE",
  systemQty: "10",
  physicalQty: null,
  difference: null,
  reason: null,
  unitCost: "10000",
  expiresAt: "2027-01-05",
  ...over,
});

const detailInProgress = {
  countId: "count-1",
  docNumber: "OPN-202612-001",
  locationId: "loc-wh",
  locationCode: "WAREHOUSE",
  locationName: "Gudang",
  status: "IN_PROGRESS",
  note: null,
  startedBy: "admin-1",
  startedByName: "Admin",
  startedAt: "2026-12-14T01:00:00Z",
  decidedBy: null,
  decidedByName: null,
  decidedAt: null,
  cancelReason: null,
  items: [
    item({}),
    item({
      itemId: "item-2",
      batchId: "batch-2",
      batchCode: "B-0002",
      systemQty: "5",
      unitCost: "11000",
      batchStatus: "QUARANTINE",
    }),
  ],
  summary: { itemCount: 2, filledCount: 0, differenceCount: 0, totalDifferenceValue: "0" },
};

function page() {
  return (
    <MemoryRouter initialEntries={["/stok/opname/count-1"]}>
      <Routes>
        <Route path="/stok/opname/:countId" element={<StockCountDetailPage />} />
      </Routes>
    </MemoryRouter>
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  let keyCounter = 0;
  mocks.newIdempotencyKey.mockImplementation(() => `key-${++keyCounter}`);
  mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
  mocks.getProduct.mockResolvedValue({
    id: "product-1",
    sku: "SKU-001",
    name: "Beras Pulen",
    category_id: "cat-1",
    base_unit_id: "unit-kg",
    purchase_unit_id: "unit-kg",
    sale_unit_id: "unit-kg",
    min_stock: "5",
    is_active: true,
  });
  mocks.getProductLookups.mockResolvedValue({
    categories: [],
    units: [{ id: "unit-kg", code: "kg", name: "Kilogram", allow_fraction: true, is_active: true }],
  });
  mocks.getStockCount.mockResolvedValue(detailInProgress);
  mocks.saveStockCount.mockResolvedValue({
    countId: "count-1",
    docNumber: "OPN-202612-001",
    status: "IN_PROGRESS",
    savedCount: 2,
    items: [],
  });
  mocks.approveStockCount.mockResolvedValue({
    countId: "count-1",
    docNumber: "OPN-202612-001",
    locationId: "loc-wh",
    status: "APPROVED",
    decidedBy: "admin-1",
    decidedAt: "2026-12-14T03:00:00Z",
    items: [
      {
        itemId: "item-1",
        batchId: "batch-1",
        batchCode: "B-0001",
        productId: "product-1",
        systemQty: "10",
        physicalQty: "8",
        difference: "-2",
        movementType: "ADJUSTMENT_OUT",
        unitCost: "10000",
        valueDifference: "-20000",
        reason: "kurang dua",
      },
    ],
    itemCount: 2,
    differenceCount: 1,
    totalDifferenceValue: "-20000",
    idempotencyKey: "key-1",
  });
  mocks.cancelStockCount.mockResolvedValue({
    countId: "count-1",
    docNumber: "OPN-202612-001",
    status: "CANCELLED",
    cancelReason: "salah hitung",
    decidedBy: "admin-1",
    decidedAt: "2026-12-14T03:00:00Z",
  });
});

describe("StockCountDetailPage", () => {
  it("ADMIN mengisi fisik, selisih tampil, simpan sebagian membersihkan kotor, lalu setujui lewat modal", async () => {
    const user = userEvent.setup();
    // Setelah simpan, muat ulang mengembalikan item terisi.
    const savedDetail = {
      ...detailInProgress,
      items: [
        item({ physicalQty: "8", difference: "-2", reason: "kurang dua" }),
        item({
          itemId: "item-2",
          batchId: "batch-2",
          batchCode: "B-0002",
          systemQty: "5",
          unitCost: "11000",
          batchStatus: "QUARANTINE",
          physicalQty: "5",
          difference: "0",
        }),
      ],
      summary: { itemCount: 2, filledCount: 2, differenceCount: 1, totalDifferenceValue: "-20000" },
    };
    mocks.getStockCount
      .mockResolvedValueOnce(detailInProgress)
      .mockResolvedValue(savedDetail);
    render(page());

    expect(await screen.findByRole("heading", { name: "OPN-202612-001" })).toBeInTheDocument();
    expect(screen.getByText(/0 dari 2 baris terisi/)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /Setujui & Sesuaikan Stok/i })).toBeDisabled();

    const fisikInputs = screen.getAllByLabelText(/Kuantitas fisik/);
    await user.type(fisikInputs[0] as HTMLElement, "8");
    await user.type(screen.getAllByLabelText(/Alasan B-0001/)[0] as HTMLElement, "kurang dua");
    await user.type(fisikInputs[1] as HTMLElement, "5");

    expect((await screen.findAllByText(/ada perubahan belum disimpan/i)).length).toBeGreaterThan(0);
    expect(screen.getAllByText(/kurang/).length).toBeGreaterThan(0);

    await user.click(screen.getByRole("button", { name: /^Simpan$/i }));
    await waitFor(() => expect(mocks.saveStockCount).toHaveBeenCalledTimes(1));
    const savedArg = mocks.saveStockCount.mock.calls[0]?.[0] as {
      items: { batchId: string; physicalQty: string }[];
    };
    expect(savedArg.items).toHaveLength(2);

    // Sesudah muat ulang, Setujui aktif (tanpa kotor, lengkap, beralasan).
    const approveBtn = await screen.findByRole("button", { name: /Setujui & Sesuaikan Stok/i });
    await waitFor(() => expect(approveBtn).toBeEnabled());
    mocks.getStockCount.mockResolvedValue({ ...savedDetail, status: "APPROVED" });

    await user.click(approveBtn);
    expect(await screen.findByText(/tidak bisa dibatalkan/i)).toBeInTheDocument();
    expect(screen.getAllByText(/-Rp20\.000|-20000/).length).toBeGreaterThan(0);
    await user.click(screen.getByRole("button", { name: /Ya, setujui/i }));

    await waitFor(() => expect(mocks.approveStockCount).toHaveBeenCalledTimes(1));
    expect(mocks.approveStockCount).toHaveBeenCalledWith({
      countId: "count-1",
      idempotencyKey: "key-1",
    });
    expect(await screen.findByText(/Hasil penyesuaian stok/i)).toBeInTheDocument();
  });

  it("selisih tanpa alasan menahan Setujui", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "OPN-202612-001" });

    const fisikInputs = screen.getAllByLabelText(/Kuantitas fisik/);
    await user.type(fisikInputs[0] as HTMLElement, "8");
    await user.type(fisikInputs[1] as HTMLElement, "5");

    expect(screen.getByRole("button", { name: /Setujui & Sesuaikan Stok/i })).toBeDisabled();
    expect(screen.getByText(/tanpa alasan/i)).toBeInTheDocument();
  });

  it("galat STK02 saat setujui dijelaskan dengan batch terkait", async () => {
    const user = userEvent.setup();
    const { StockServiceError } = await import("../services/stockService");
    const bothFilled = {
      ...detailInProgress,
      items: [
        item({ physicalQty: "8", difference: "-2", reason: "kurang dua" }),
        item({
          itemId: "item-2",
          batchId: "batch-2",
          batchCode: "B-0002",
          systemQty: "5",
          unitCost: "11000",
          batchStatus: "QUARANTINE",
          physicalQty: "5",
          difference: "0",
        }),
      ],
    };
    mocks.getStockCount.mockResolvedValue(bothFilled);
    mocks.approveStockCount.mockRejectedValue(
      new StockServiceError("Saldo tidak mencukupi.", "STK02", { batch_code: "B-0001" }),
    );
    render(page());
    await screen.findByRole("heading", { name: "OPN-202612-001" });

    await user.click(screen.getByRole("button", { name: /Setujui & Sesuaikan Stok/i }));
    await user.click(await screen.findByRole("button", { name: /Ya, setujui/i }));

    expect(
      await screen.findByText(/Penyesuaian membuat stok minus; periksa kembali hitungan \(batch B-0001\)/i),
    ).toBeInTheDocument();
  });

  it("batal beralasan lewat modal; alasan pendek ditolak", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "OPN-202612-001" });

    await user.click(screen.getByRole("button", { name: /Batalkan Opname/i }));
    await user.type(screen.getByLabelText("Alasan pembatalan"), "ab");
    await user.click(screen.getByRole("button", { name: /Ya, batalkan opname/i }));
    expect(await screen.findByText(/minimal 3 karakter/i)).toBeInTheDocument();
    expect(mocks.cancelStockCount).not.toHaveBeenCalled();

    await user.clear(screen.getByLabelText("Alasan pembatalan"));
    await user.type(screen.getByLabelText("Alasan pembatalan"), "salah hitung lokasi");
    await user.click(screen.getByRole("button", { name: /Ya, batalkan opname/i }));

    await waitFor(() =>
      expect(mocks.cancelStockCount).toHaveBeenCalledWith({
        countId: "count-1",
        reason: "salah hitung lokasi",
      }),
    );
  });

  it("OWNER hanya baca: tanpa tombol aksi dan input nonaktif", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
    render(page());
    await screen.findByRole("heading", { name: "OPN-202612-001" });

    expect(screen.queryByRole("button", { name: /^Simpan$/i })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /Setujui & Sesuaikan Stok/i })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /Batalkan Opname/i })).not.toBeInTheDocument();
    expect(screen.queryByLabelText(/Kuantitas fisik/)).not.toBeInTheDocument();
  });

  it("status final APPROVED membuat semua baca-saja untuk ADMIN juga", async () => {
    mocks.getStockCount.mockResolvedValue({
      ...detailInProgress,
      status: "APPROVED",
      decidedBy: "admin-1",
      decidedByName: "Admin",
      decidedAt: "2026-12-14T03:00:00Z",
      items: detailInProgress.items.map((i) => ({
        ...i,
        physicalQty: i.systemQty,
        difference: "0",
      })),
    });
    render(page());
    await screen.findByRole("heading", { name: "OPN-202612-001" });

    expect(screen.queryByRole("button", { name: /^Simpan$/i })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /Setujui & Sesuaikan Stok/i })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /Batalkan Opname/i })).not.toBeInTheDocument();
    expect(screen.getByText(/Disetujui oleh Admin/)).toBeInTheDocument();
  });
});
