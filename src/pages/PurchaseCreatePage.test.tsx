import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { PurchaseCreatePage } from "./PurchaseCreatePage";

const mocks = vi.hoisted(() => ({
  getProductLookups: vi.fn(),
  listProductMaster: vi.fn(),
  getProductConversions: vi.fn(),
  listSuppliers: vi.fn(),
  previewPurchase: vi.fn(),
  createPurchase: vi.fn(),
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
  getProductConversions: mocks.getProductConversions,
}));
vi.mock("../services/supplierService", () => ({
  SupplierServiceError: class SupplierServiceError extends Error {
    code?: string;
    constructor(message: string, code?: string) {
      super(message);
      this.name = "SupplierServiceError";
      this.code = code;
    }
  },
  listSuppliers: mocks.listSuppliers,
}));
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
  previewPurchase: mocks.previewPurchase,
  createPurchase: mocks.createPurchase,
  newIdempotencyKey: mocks.newIdempotencyKey,
}));

const product = {
  id: "product-1",
  sku: "SKU-001",
  name: "Beras Pulen",
  category_id: "cat-1",
  base_unit_id: "unit-kg",
  purchase_unit_id: "unit-karung",
  sale_unit_id: "unit-kg",
  min_stock: "5",
  is_active: true,
  normal_price: null,
  reference_cost: null,
  price_below_cost: false,
};

const previewResult = (change: string | null) => ({
  items: [
    {
      index: 1,
      productId: "product-1",
      productName: "Beras Pulen",
      sku: "SKU-001",
      unitId: "unit-karung",
      unitCode: "karung",
      unitName: "Karung",
      quantity: "2",
      factorToBase: "25",
      baseQuantity: "50",
      unitPrice: "240000",
      lineTotal: "480000",
      discountAllocated: "8024",
      lineNet: "471976",
      unitCost: "9440",
      roundingDiff: "-24",
      expiresAt: null,
      currentReferenceCost: "9000",
      costChangePercent: change,
    },
  ],
  subtotal: "480000",
  discount: "8500",
  total: "471976",
});

function page() {
  return (
    <MemoryRouter initialEntries={["/pembelian/baru"]}>
      <Routes>
        <Route path="/pembelian/baru" element={<PurchaseCreatePage />} />
      </Routes>
    </MemoryRouter>
  );
}

async function fillSupplierAndRow(
  user: ReturnType<typeof userEvent.setup>,
) {
  await user.type(screen.getByPlaceholderText("Cari supplier aktif"), "Supplier");
  await user.click(await screen.findByRole("button", { name: /Supplier A/ }));
  await user.type(screen.getByLabelText("Produk"), "Beras");
  await user.click(await screen.findByRole("button", { name: /Beras Pulen/ }));
  await user.type(screen.getByLabelText("Jumlah"), "2");
  await user.type(screen.getByLabelText(/Harga beli/), "240000");
  const discountInput = screen.getByLabelText(/Diskon nota/);
  await user.clear(discountInput);
  await user.type(discountInput, "8500");
}

beforeEach(() => {
  vi.clearAllMocks();
  let keyCounter = 0;
  mocks.newIdempotencyKey.mockImplementation(() => `key-${++keyCounter}`);
  mocks.getProductLookups.mockResolvedValue({
    categories: [],
    units: [
      { id: "unit-kg", code: "kg", name: "Kilogram", allow_fraction: true, is_active: true },
      { id: "unit-karung", code: "karung", name: "Karung", allow_fraction: false, is_active: true },
    ],
  });
  mocks.listProductMaster.mockResolvedValue({ items: [product], total: 1, limit: 10, offset: 0 });
  mocks.getProductConversions.mockResolvedValue([
    { id: "conv-1", product_id: "product-1", unit_id: "unit-karung", factor_to_base: "25" },
  ]);
  mocks.listSuppliers.mockResolvedValue({
    items: [
      { id: "sup-1", name: "Supplier A", contact_person: null, phone: null, address: null, notes: null, is_active: true },
    ],
    total: 1,
    limit: 10,
    offset: 0,
  });
  mocks.previewPurchase.mockResolvedValue(previewResult("4.89"));
  mocks.createPurchase.mockResolvedValue({
    purchaseId: "pur-1",
    docNumber: "PUR-202612-001",
    purchaseDate: "2026-12-15",
    supplierId: "sup-1",
    supplierName: null,
    supplierInvoice: null,
    locationCode: "WAREHOUSE",
    locationId: "loc-wh",
    subtotal: "480000",
    discount: "8500",
    total: "471976",
    paidTotal: "471976",
    remaining: "0",
    paymentStatus: "PAID",
    note: null,
    items: [
      {
        productId: "product-1",
        productName: "Beras Pulen",
        sku: "SKU-001",
        unitId: "unit-karung",
        unitCode: "karung",
        quantity: "2",
        factorToBase: "25",
        baseQuantity: "50",
        unitPrice: "240000",
        lineTotal: "480000",
        discountAllocated: "8024",
        lineNet: "471976",
        unitCost: "9440",
        roundingDiff: "-24",
        batchId: "batch-1",
        batchCode: "B-9001",
        expiresAt: null,
      },
    ],
    idempotencyKey: "key-1",
  });
});

describe("PurchaseCreatePage", () => {
  it("preview menampilkan satuan dasar dan perubahan modal, lalu simpan lewat konfirmasi", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "Catat Pembelian" });
    await fillSupplierAndRow(user);

    expect(screen.getByLabelText("Satuan pembelian")).toHaveValue("unit-karung");
    await user.click(screen.getByRole("button", { name: "Periksa Perhitungan" }));

    await waitFor(() => expect(mocks.previewPurchase).toHaveBeenCalledTimes(1));
    expect(await screen.findByText(/= 50 kg/)).toBeInTheDocument();
    expect(screen.getByText(/Modal acuan Rp9\.000 → Rp9\.440, \+4\.89%/)).toBeInTheDocument();

    await user.click(screen.getByRole("button", { name: "Simpan Pembelian" }));
    expect(await screen.findByText(/Stok akan bertambah dan pembelian tidak bisa dihapus\./i)).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: /Ya, simpan pembelian/i }));

    await waitFor(() => expect(mocks.createPurchase).toHaveBeenCalledTimes(1));
    expect(mocks.createPurchase).toHaveBeenCalledWith(
      expect.objectContaining({
        supplierId: "sup-1",
        discount: "8500",
        paidAmount: "471976",
        paymentMethod: "CASH",
        idempotencyKey: "key-1",
      }),
    );
    expect(await screen.findByText(/PUR-202612-001/)).toBeInTheDocument();
    expect(screen.getByText(/B-9001/)).toBeInTheDocument();
    expect(screen.getByRole("link", { name: /Lihat detail pembelian/i })).toHaveAttribute(
      "href",
      "/pembelian/pur-1",
    );
  });

  it("perubahan modal acuan amber mencapai 10% ditandai pada lencana", async () => {
    const user = userEvent.setup();
    mocks.previewPurchase.mockResolvedValue(previewResult("25"));
    render(page());
    await screen.findByRole("heading", { name: "Catat Pembelian" });
    await fillSupplierAndRow(user);

    await user.click(screen.getByRole("button", { name: "Periksa Perhitungan" }));

    const badge = await screen.findByText(/Modal acuan Rp9\.000 → Rp9\.440, \+25%/);
    expect(badge.className).toMatch(/warning/);
  });

  it("mengedit isian sesudah preview membuat preview kedaluwarsa dan menonaktifkan Simpan", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "Catat Pembelian" });
    await fillSupplierAndRow(user);
    await user.click(screen.getByRole("button", { name: "Periksa Perhitungan" }));
    await screen.findByText(/= 50 kg/);
    expect(screen.getByRole("button", { name: "Simpan Pembelian" })).toBeEnabled();

    const qty = screen.getByLabelText("Jumlah");
    await user.clear(qty);
    await user.type(qty, "3");

    expect(await screen.findByText(/Klik Periksa Perhitungan lagi/i)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Simpan Pembelian" })).toBeDisabled();
  });

  it("memakai ulang kunci idempotensi saat coba lagi sesudah galat simpan", async () => {
    const user = userEvent.setup();
    const { PurchaseServiceError: FakePurchaseError } =
      await import("../services/purchaseService");
    mocks.createPurchase
      .mockRejectedValueOnce(new FakePurchaseError("Kuantitas tidak valid.", "MD02"))
      .mockResolvedValueOnce({
        purchaseId: "pur-1",
        docNumber: "PUR-202612-001",
        purchaseDate: "2026-12-15",
        supplierId: "sup-1",
        supplierName: null,
        supplierInvoice: null,
        locationCode: "WAREHOUSE",
        locationId: "loc-wh",
        subtotal: "480000",
        discount: "8500",
        total: "471976",
        paidTotal: "471976",
        remaining: "0",
        paymentStatus: "PAID",
        note: null,
        items: [],
        idempotencyKey: "key-1",
      });
    render(page());
    await screen.findByRole("heading", { name: "Catat Pembelian" });
    await fillSupplierAndRow(user);
    await user.click(screen.getByRole("button", { name: "Periksa Perhitungan" }));
    await screen.findByText(/= 50 kg/);

    await user.click(screen.getByRole("button", { name: "Simpan Pembelian" }));
    await user.click(await screen.findByRole("button", { name: /Ya, simpan pembelian/i }));
    expect(await screen.findByText(/Kuantitas tidak valid\./i)).toBeInTheDocument();

    await user.click(screen.getByRole("button", { name: "Simpan Pembelian" }));
    await user.click(await screen.findByRole("button", { name: /Ya, simpan pembelian/i }));
    await waitFor(() => expect(mocks.createPurchase).toHaveBeenCalledTimes(2));
    const firstKey = mocks.createPurchase.mock.calls[0]?.[0]?.idempotencyKey;
    const secondKey = mocks.createPurchase.mock.calls[1]?.[0]?.idempotencyKey;
    expect(firstKey).toBe("key-1");
    expect(secondKey).toBe(firstKey);
  });

  it("tanggal pembelian diketik DD-MM-YYYY dan terkirim sebagai ISO ke RPC", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "Catat Pembelian" });
    await fillSupplierAndRow(user);

    const dateInput = screen.getByLabelText("Tanggal pembelian");
    expect((dateInput as HTMLInputElement).value).toMatch(/^\d{2}-\d{2}-\d{4}$/);
    await user.clear(dateInput);
    await user.type(dateInput, "15122026");
    expect(dateInput).toHaveValue("15-12-2026");

    await user.click(screen.getByRole("button", { name: "Periksa Perhitungan" }));
    await screen.findByText(/= 50 kg/);
    await user.click(screen.getByRole("button", { name: "Simpan Pembelian" }));
    await user.click(await screen.findByRole("button", { name: /Ya, simpan pembelian/i }));

    await waitFor(() => expect(mocks.createPurchase).toHaveBeenCalledTimes(1));
    expect(mocks.createPurchase).toHaveBeenCalledWith(
      expect.objectContaining({ purchaseDate: "2026-12-15" }),
    );
  });

  it("supplier sementara: banner lunas wajib dan opsi Tempo nonaktif", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "Catat Pembelian" });

    await user.click(screen.getByLabelText(/Supplier sementara/));
    expect(await screen.findByText(/Supplier sementara wajib dibayar lunas\./i)).toBeInTheDocument();
    expect(screen.getByRole("option", { name: /Tempo/ })).toBeDisabled();
    await user.type(screen.getByLabelText("Nama supplier sementara"), "Toko Sumber");
    expect(screen.getByLabelText("Nama supplier sementara")).toHaveValue("Toko Sumber");
  });

  it("validasi baris kosong sebelum memanggil preview", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findByRole("heading", { name: "Catat Pembelian" });

    await user.click(screen.getByRole("button", { name: "Periksa Perhitungan" }));

    expect(await screen.findByText(/Pilih supplier tetap terlebih dahulu\./i)).toBeInTheDocument();
    expect(mocks.previewPurchase).not.toHaveBeenCalled();
  });
});
