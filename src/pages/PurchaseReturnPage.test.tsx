import {
  fireEvent,
  render,
  screen,
  waitFor,
} from "@testing-library/react";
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
    purchaseReturnableGet: vi.fn(),
    purchaseReturnPreview: vi.fn(),
    purchaseReturnCreate: vi.fn(),
  };
});

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../utils/idempotency", () => ({
  usePayloadIdempotencyKey: () => ({
    get: () => "idk-test",
    reset: vi.fn(),
  }),
}));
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
  isFullReturn: true,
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
      batchId: "b-1",
      batchCode: "B-0194",
      quantityBeli: "10",
      quantityReturned: "0",
      quantityReturnable: "10",
      quantityRetur: "10",
      baseQuantityRetur: "250",
      valueRetur: "2950000",
      lineNet: "2950000",
      valueSisa: "0",
      quantitySisa: "10",
      stokTersedia: "250",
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
  isFullReturn: true,
  idempotencyKey: "idk-test",
};

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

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
  it("ADMIN: pratinjau PAID (utang berkurang 0, uang kembali transfer) lalu simpan", async () => {
    render(page());

    expect(await screen.findByText("Beras Pandan Wangi")).toBeInTheDocument();
    expect(mocks.purchaseReturnableGet).toHaveBeenCalledWith("pur-1");
    expect(
      screen.getByText(
        /sudah diretur 0 karung · sisa bisa diretur 10 karung/,
      ),
    ).toBeInTheDocument();
    expect(screen.getByText("PUR-202612-003")).toBeInTheDocument();

    const quantityInput = screen.getByLabelText("Jumlah retur");
    fireEvent.change(quantityInput, { target: { value: "10" } });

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

    const saveButton = screen.getByRole("button", {
      name: "Simpan Retur Supplier",
    });
    expect(saveButton).toBeDisabled();

    fireEvent.change(screen.getByLabelText("Alasan retur ke supplier"), {
      target: { value: "Barang rusak" },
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
      idempotencyKey: "idk-test",
    });

    expect(
      await screen.findByText("Retur Supplier Tersimpan"),
    ).toBeInTheDocument();
    expect(screen.getByText("PRT-202612-002")).toBeInTheDocument();
    expect(screen.getByText(/Uang kembali transfer/)).toBeInTheDocument();
  });

  it("input dan fokus tidak hilang saat pratinjau dihitung ulang; Simpan nonaktif sampai pratinjau cocok", async () => {
    const first = deferred<PurchaseReturnPreviewResult>();
    const second = deferred<PurchaseReturnPreviewResult>();
    mocks.purchaseReturnPreview
      .mockReturnValueOnce(first.promise)
      .mockReturnValueOnce(second.promise);

    render(page());
    const input = (await screen.findByLabelText(
      "Jumlah retur",
    )) as HTMLInputElement;
    fireEvent.change(screen.getByLabelText("Alasan retur ke supplier"), {
      target: { value: "Barang rusak" },
    });

    input.focus();
    fireEvent.change(input, { target: { value: "2" } });
    expect(document.activeElement).toBe(input);
    expect(input).toHaveValue("2");

    await waitFor(
      () => expect(mocks.purchaseReturnPreview).toHaveBeenCalledTimes(1),
      { timeout: 2000 },
    );
    expect(mocks.purchaseReturnPreview).toHaveBeenNthCalledWith(1, "pur-1", [
      { purchaseItemId: "pi-1", quantity: "2" },
    ]);

    first.resolve({
      ...PAID_PREVIEW,
      isFullReturn: false,
      totalValue: "590000",
      payableReduction: "400000",
      refundReceived: "190000",
      items: [
        {
          ...PAID_PREVIEW.items[0],
          quantityRetur: "2",
          baseQuantityRetur: "50",
          valueRetur: "590000",
          quantitySisa: "8",
          valueSisa: "2360000",
          quantityReturnable: "8",
          quantityReturned: "2",
        },
      ],
    });
    expect(await screen.findByText("Rp590.000")).toBeInTheDocument();
    const saveButton = screen.getByRole("button", {
      name: "Simpan Retur Supplier",
    });
    await waitFor(() => expect(saveButton).not.toBeDisabled());

    input.focus();
    fireEvent.change(input, { target: { value: "3" } });
    expect(screen.getByLabelText("Jumlah retur")).toBe(input);
    expect(input).toHaveValue("3");
    expect(document.activeElement).toBe(input);
    expect(saveButton).toBeDisabled();

    await waitFor(
      () => expect(mocks.purchaseReturnPreview).toHaveBeenCalledTimes(2),
      { timeout: 2000 },
    );
    expect(mocks.purchaseReturnPreview).toHaveBeenNthCalledWith(2, "pur-1", [
      { purchaseItemId: "pi-1", quantity: "3" },
    ]);
    expect(mocks.purchaseReturnPreview).toHaveBeenNthCalledWith(2, "pur-1", [
      { purchaseItemId: "pi-1", quantity: "3" },
    ]);

    second.resolve({
      ...PAID_PREVIEW,
      isFullReturn: false,
      totalValue: "885000",
      payableReduction: "600000",
      refundReceived: "285000",
      items: [
        {
          ...PAID_PREVIEW.items[0],
          quantityRetur: "3",
          baseQuantityRetur: "75",
          valueRetur: "885000",
          quantitySisa: "7",
          valueSisa: "2065000",
          quantityReturnable: "7",
          quantityReturned: "3",
        },
      ],
    });
    expect(await screen.findByText("Rp885.000")).toBeInTheDocument();
    await waitFor(() => expect(saveButton).not.toBeDisabled());
    expect(screen.getByLabelText("Jumlah retur")).toBe(input);
    expect(document.activeElement).toBe(input);
  });

  it("galat bisnis pratinjau menampilkan kode + pesan server apa adanya", async () => {
    mocks.purchaseReturnPreview.mockRejectedValue(
      new mocks.PurchaseReturnServiceError(
        "PRT02: Kuantitas retur melebihi sisa yang dapat diretur.",
        "PRT02",
        { quantity_requested: 10, quantity_returnable: 8 },
        "business",
      ),
    );
    render(page());

    const input = await screen.findByLabelText("Jumlah retur");
    fireEvent.change(input, { target: { value: "10" } });

    expect(
      await screen.findByText(
        "PRT02: Kuantitas retur melebihi sisa yang dapat diretur.",
      ),
    ).toBeInTheDocument();
    expect(
      screen.getByRole("button", { name: "Coba hitung ulang" }),
    ).toBeInTheDocument();
    expect(
      screen.getByRole("button", { name: "Simpan Retur Supplier" }),
    ).toBeDisabled();
  });

  it("galat bisnis simpan menampilkan kode + pesan server apa adanya", async () => {
    mocks.purchaseReturnCreate.mockRejectedValue(
      new mocks.PurchaseReturnServiceError(
        "PRT04: Alasan retur wajib diisi minimal 3 karakter dan maksimal 500 karakter.",
        "PRT04",
        undefined,
        "business",
      ),
    );
    render(page());

    fireEvent.change(await screen.findByLabelText("Jumlah retur"), {
      target: { value: "2" },
    });
    fireEvent.change(screen.getByLabelText("Alasan retur ke supplier"), {
      target: { value: "Barang rusak" },
    });
    const saveButton = screen.getByRole("button", {
      name: "Simpan Retur Supplier",
    });
    await waitFor(() => expect(saveButton).not.toBeDisabled());
    fireEvent.click(saveButton);

    expect(
      await screen.findByText(
        "PRT04: Alasan retur wajib diisi minimal 3 karakter dan maksimal 500 karakter.",
      ),
    ).toBeInTheDocument();
    expect(
      screen.getByRole("button", { name: "Simpan Retur Supplier" }),
    ).not.toBeDisabled();
  });

  it("galat jaringan dan format respons dibedakan dengan pesan teknis jelas", async () => {
    mocks.purchaseReturnPreview
      .mockRejectedValueOnce(
        new mocks.PurchaseReturnServiceError(
          "Tidak dapat terhubung ke server (purchase_return_preview): Failed to fetch. Periksa koneksi lalu coba lagi.",
          undefined,
          undefined,
          "network",
        ),
      )
      .mockRejectedValueOnce(
        new mocks.PurchaseReturnServiceError(
          "Respons server tidak valid (purchase_return_preview): Format quantity_beli dari server tidak valid.",
          undefined,
          undefined,
          "parse",
        ),
      );
    const first = render(page());

    fireEvent.change(await screen.findByLabelText("Jumlah retur"), {
      target: { value: "2" },
    });
    expect(
      await screen.findByText(
        /Tidak dapat terhubung ke server \(purchase_return_preview\): Failed to fetch/,
      ),
    ).toBeInTheDocument();
    first.unmount();

    render(page());
    fireEvent.change(await screen.findByLabelText("Jumlah retur"), {
      target: { value: "2" },
    });
    expect(
      await screen.findByText(
        /Respons server tidak valid \(purchase_return_preview\): Format quantity_beli/,
      ),
    ).toBeInTheDocument();
  });

  it("AUTH2 saat memuat data ditampilkan sebagai penolakan akses yang jelas", async () => {
    mocks.purchaseReturnableGet.mockRejectedValue(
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
  });

  it("OWNER ditolak dengan alasan jelas dan tidak memanggil layanan tulis", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
    render(page());

    expect(
      await screen.findByText("Hanya Admin yang dapat membuat retur supplier."),
    ).toBeInTheDocument();
    expect(
      screen.getByText("Anda tidak memiliki akses ke data ini."),
    ).toBeInTheDocument();
    expect(mocks.purchaseReturnableGet).not.toHaveBeenCalled();
    expect(mocks.purchaseReturnPreview).not.toHaveBeenCalled();
    expect(mocks.purchaseReturnCreate).not.toHaveBeenCalled();
  });

  it("kasir ditolak dan tidak memanggil layanan", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "CASHIER" } });
    render(page());

    expect(
      await screen.findByText("Anda tidak memiliki akses ke data ini."),
    ).toBeInTheDocument();
    expect(mocks.purchaseReturnableGet).not.toHaveBeenCalled();
    expect(mocks.purchaseReturnPreview).not.toHaveBeenCalled();
  });
});
