import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { CashierSessionProvider } from "../components/CashierSessionContext";
import { PosPage } from "./PosPage";
import { SaleServiceError } from "../services/saleService";
import type {
  SaleApprovalRequired,
  SaleCreateResult,
  SalePreviewResult,
} from "../services/saleService";

const mocks = vi.hoisted(() => ({
  salePreview: vi.fn(),
  saleCreate: vi.fn(),
  cashSessionCurrent: vi.fn(),
  listStockSummary: vi.fn(),
  getProductLookups: vi.fn(),
  getProduct: vi.fn(),
  getProductConversions: vi.fn(),
  listCustomers: vi.fn(),
  receivableCustomerGet: vi.fn(),
  useAuth: vi.fn(),
  approvalCounter: 0,
  approvalProps: [] as Array<{
    action: string;
    subject: unknown;
    amount: string;
    open: boolean;
  }>,
}));

vi.mock("../components/ApprovalModal", () => ({
  ApprovalModal: (props: {
    open: boolean;
    action: string;
    subject: unknown;
    amount: string;
    onApproved: (grant: {
      approvalId: string;
      action: string;
      expiresAt: string;
      approverName: string;
    }) => void;
    onCancel: () => void;
  }) => {
    mocks.approvalProps.push({
      action: props.action,
      subject: props.subject,
      amount: props.amount,
      open: props.open,
    });
    if (!props.open) return null;
    return (
      <div role="dialog" aria-label="Modal Persetujuan">
        <span data-testid="approval-action">{props.action}</span>
        <span data-testid="approval-amount">{props.amount}</span>
        <span data-testid="approval-subject">
          {JSON.stringify(props.subject)}
        </span>
        <button
          type="button"
          onClick={() => {
            mocks.approvalCounter += 1;
            props.onApproved({
              approvalId: `apr-${mocks.approvalCounter}`,
              action: props.action,
              expiresAt: new Date(Date.now() + 300000).toISOString(),
              approverName: "Admin Uji",
            });
          }}
        >
          Setujui Persetujuan
        </button>
        <button type="button" onClick={props.onCancel}>
          Batalkan Persetujuan
        </button>
      </div>
    );
  },
}));

vi.mock("../services/saleService", () => ({
  SaleServiceError: class SaleServiceError extends Error {
    code?: string;
    details?: Record<string, unknown>;
    constructor(
      message: string,
      code?: string,
      details?: Record<string, unknown>,
    ) {
      super(message);
      this.name = "SaleServiceError";
      this.code = code;
      this.details = details;
    }
  },
  salePreview: mocks.salePreview,
  saleCreate: mocks.saleCreate,
}));
vi.mock("../services/cashService", () => ({
  cashSessionCurrent: mocks.cashSessionCurrent,
}));
vi.mock("../services/stockService", () => ({
  listStockSummary: mocks.listStockSummary,
}));
vi.mock("../services/productService", () => ({
  getProductLookups: mocks.getProductLookups,
  getProduct: mocks.getProduct,
  getProductConversions: mocks.getProductConversions,
}));
vi.mock("../services/customerService", () => ({
  listCustomers: mocks.listCustomers,
}));
vi.mock("../services/receivableService", () => ({
  receivableCustomerGet: mocks.receivableCustomerGet,
}));

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));

const PRODUCTS = [
  {
    productId: "p-1",
    sku: "BRG-001",
    name: "Beras Pandan Wangi",
    baseUnitId: "kg",
    baseUnitCode: "kg",
    baseUnitName: "Kilogram",
    minStock: "5",
    warehouseQty: "20",
    storeQty: "10",
    totalQty: "30",
    inventoryValue: "100000",
    isLow: false,
    isOut: false,
    hasExpiring: false,
    nearestExpiry: null,
    status: "ACTIVE",
  },
  {
    productId: "p-2",
    sku: "GUL-001",
    name: "Gula Pasir",
    baseUnitId: "kg",
    baseUnitCode: "kg",
    baseUnitName: "Kilogram",
    minStock: "5",
    warehouseQty: "0",
    storeQty: "0",
    totalQty: "0",
    inventoryValue: "0",
    isLow: true,
    isOut: true,
    hasExpiring: false,
    nearestExpiry: null,
    status: "ACTIVE",
  },
];

const CUSTOMER = {
  id: "c-1",
  name: "Ibu Sari",
  phone: "0812",
  address: null,
  category: "LANGGANAN" as const,
  is_active: true,
};

const BASE_LINE = {
  productId: "p-1",
  productName: "Beras Pandan Wangi",
  sku: "BRG-001",
  unitId: "kg",
  unitCode: "kg",
  unitName: "Kilogram",
  quantity: "1",
  baseQuantity: "1",
  useWholesale: false,
  priceSource: "NORMAL" as const,
  unitPrice: "12300",
  lineSubtotal: "12300",
  discountAmount: "0",
  lineNet: "12300",
  belowCost: false,
  storeAvailableBaseQuantity: "10",
  issues: [] as Array<{ code: string; message: string }>,
};

function makePreview(
  overrides: Partial<SalePreviewResult> = {},
): SalePreviewResult {
  return {
    customerId: null,
    lines: [BASE_LINE],
    subtotal: "12300",
    discountTotal: "0",
    totalExact: "12300",
    totalIfCash: "12500",
    roundingIfCash: "200",
    totalFinal: null,
    rounding: null,
    payment: {
      cashReceived: "10000",
      qris: "5000",
      transfer: "0",
      credit: null,
      nonCash: "5000",
      totalFinal: "12500",
      rounding: "200",
      cashDue: "7500",
      change: "2500",
      paymentValid: true,
      paymentIssue: null,
    },
    canCheckout: true,
    cashSessionOpen: true,
    needsCashSession: false,
    approvalsRequired: [],
    ...overrides,
  };
}

const SAVED: SaleCreateResult = {
  saleId: "sale-1",
  saleNumber: "SAL-202612-014",
  soldAt: "2026-12-16T02:22:00Z",
  totalExact: "12300",
  roundingAmount: "200",
  totalFinal: "12500",
  cashReceived: "10000",
  cashDue: "7500",
  changeGiven: "2500",
  qrisAmount: "5000",
  transferAmount: "0",
  creditAmount: "0",
  lines: [
    {
      productId: "p-1",
      productName: "Beras Pandan Wangi",
      quantity: "1",
      unitPrice: "12300",
      lineNet: "12300",
    },
  ],
  idempotencyKey: "idem-1",
};

function renderPos(
  options: {
    session?: { sessionId: string; epoch: number } | null;
    role?: "OWNER" | "ADMIN" | "CASHIER";
  } = {},
) {
  const session =
    options.session === undefined
      ? { sessionId: "cs-1", epoch: 3 }
      : options.session;
  mocks.useAuth.mockReturnValue({
    status: "authenticated",
    user: {
      id: "u-1",
      email: "u@example.test",
      fullName: "Pengguna",
      role: options.role ?? "CASHIER",
    },
  });
  return render(
    <MemoryRouter initialEntries={["/kasir"]}>
      <CashierSessionProvider initialSession={session}>
        <Routes>
          <Route path="/kasir" element={<PosPage />} />
          <Route path="/kas" element={<div>HALAMAN KAS</div>} />
          <Route
            path="/stok/permintaan"
            element={<div>HALAMAN PERMINTAAN STOK</div>}
          />
          <Route path="/piutang/:id" element={<div>HALAMAN PIUTANG</div>} />
          <Route
            path="/penjualan/:id"
            element={<div>HALAMAN DETAIL PENJUALAN</div>}
          />
        </Routes>
      </CashierSessionProvider>
    </MemoryRouter>,
  );
}

async function addBeras() {
  const addButton = await screen.findByRole(
    "button",
    { name: "Tambah Beras Pandan Wangi" },
    { timeout: 4000 },
  );
  fireEvent.click(addButton);
  return screen.findByLabelText("Kuantitas kg", {}, { timeout: 3000 });
}

async function openConfirmAndApprove() {
  const saveButton = await screen.findByRole(
    "button",
    { name: "Simpan Transaksi" },
    { timeout: 4000 },
  );
  await waitFor(() => expect(saveButton).not.toBeDisabled());
  fireEvent.click(saveButton);
  fireEvent.click(
    await screen.findByRole("button", { name: "Konfirmasi & Simpan" }),
  );
}

beforeEach(() => {
  vi.resetAllMocks();
  vi.useRealTimers();
  mocks.approvalCounter = 0;
  mocks.approvalProps.length = 0;
  mocks.cashSessionCurrent.mockResolvedValue({ status: "OPEN" });
  mocks.listStockSummary.mockResolvedValue({
    items: PRODUCTS,
    total: 2,
    counts: { all: 2, low: 1, expiring: 0, out: 1 },
    limit: 50,
    offset: 0,
  });
  mocks.getProductLookups.mockResolvedValue({
    categories: [],
    units: [
      {
        id: "kg",
        code: "kg",
        name: "Kilogram",
        allow_fraction: true,
        is_active: true,
      },
      {
        id: "sak",
        code: "sak",
        name: "Sak",
        allow_fraction: false,
        is_active: true,
      },
    ],
  });
  mocks.getProduct.mockResolvedValue({ sale_unit_id: "kg" });
  mocks.getProductConversions.mockResolvedValue([{ unit_id: "sak" }]);
  mocks.listCustomers.mockResolvedValue({
    items: [CUSTOMER],
    total: 1,
    limit: 100,
    offset: 0,
  });
  mocks.receivableCustomerGet.mockResolvedValue({
    customerId: "c-1",
    customerName: "Ibu Sari",
    outstanding: "0",
  });
  mocks.salePreview.mockResolvedValue(makePreview());
  mocks.saleCreate.mockResolvedValue(SAVED);
});

describe("PosPage", () => {
  it("memblokir layar bila sesi kas belum OPEN dan tidak memanggil pratinjau", async () => {
    mocks.cashSessionCurrent.mockResolvedValue({ status: "CLOSED" });
    renderPos();
    expect(
      await screen.findByRole("heading", {
        name: "Buka kas terlebih dahulu.",
      }),
    ).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Buka Kas" })).toHaveAttribute(
      "href",
      "/kas",
    );
    expect(mocks.salePreview).not.toHaveBeenCalled();
  });

  it("OWNER/ADMIN dapat membuka POS tanpa sesi kasir perangkat", async () => {
    mocks.cashSessionCurrent.mockResolvedValue({ status: "OPEN" });
    for (const role of ["OWNER", "ADMIN"] as const) {
      const { container } = renderPos({ session: null, role });
      await waitFor(() =>
        expect(container.querySelector("h1#pos-title")).not.toBeNull(),
      );
      expect(container.querySelector("h1#pos-title")?.textContent).toContain(
        "Penjualan",
      );
      expect(
        container.textContent,
      ).not.toContain("Buka kas terlebih dahulu");
    }
  });

  it("OWNER menyimpan penjualan tanpa kunci sesi kasir perangkat", async () => {
    renderPos({ session: null, role: "OWNER" });
    await addBeras();
    await waitFor(() => expect(mocks.salePreview).toHaveBeenCalled(), {
      timeout: 4000,
    });
    const previewInput = mocks.salePreview.mock.calls[0][0];
    expect(previewInput).not.toHaveProperty("cashierSession");
    expect(previewInput).not.toHaveProperty("p_cashier_session_id");
    expect(previewInput).not.toHaveProperty("p_epoch");

    await openConfirmAndApprove();
    await waitFor(() => expect(mocks.saleCreate).toHaveBeenCalledTimes(1));
    const createInput = mocks.saleCreate.mock.calls[0][0];
    expect(createInput).not.toHaveProperty("cashierSession");
    expect(createInput).not.toHaveProperty("p_cashier_session_id");
    expect(createInput).not.toHaveProperty("p_epoch");
    expect(createInput).not.toHaveProperty("cashierSessionId");
    expect(
      await screen.findByRole("heading", { name: "Transaksi Tersimpan" }),
    ).toBeInTheDocument();
  });

  it("kasir tanpa sesi kasir perangkat tetap diblokir layar", async () => {
    mocks.cashSessionCurrent.mockResolvedValue({ status: "OPEN" });
    renderPos({ session: null, role: "CASHIER" });
    expect(
      await screen.findByRole("heading", { name: "Buka kas terlebih dahulu." }),
    ).toBeInTheDocument();
    expect(mocks.salePreview).not.toHaveBeenCalled();
  });

  it("memblokir layar bila tidak ada sesi kasir aktif", async () => {
    renderPos({ session: null });
    expect(
      await screen.findByRole("heading", {
        name: "Buka kas terlebih dahulu.",
      }),
    ).toBeInTheDocument();
    expect(mocks.salePreview).not.toHaveBeenCalled();
  });

  it("mencari produk lewat stock_summary_list dengan debounce 300 ms", async () => {
    const actualSetTimeout = window.setTimeout;
    let scheduled: Array<{ fn: TimerHandler; ms: number }> = [];
    vi.spyOn(window, "setTimeout").mockImplementation(((
      fn: TimerHandler,
      ms?: number,
      ...args: unknown[]
    ) => {
      if (ms === 300) {
        scheduled.push({ fn, ms });
        return 0 as unknown as number;
      }
      return actualSetTimeout(fn, ms, ...args) as unknown as number;
    }) as typeof window.setTimeout);

    renderPos();
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(mocks.listStockSummary).not.toHaveBeenCalled();
    expect(scheduled).toHaveLength(1);
    expect(scheduled[0].ms).toBe(300);

    await act(async () => {
      if (typeof scheduled[0].fn === "function") scheduled[0].fn();
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(mocks.listStockSummary).toHaveBeenCalledWith({
      search: undefined,
      filter: "ALL",
      limit: 50,
      offset: 0,
    });
    vi.restoreAllMocks();
    scheduled = [];
  });

  it("menambah produk ke keranjang, memilih satuan konversi, dan menolak duplikat", async () => {
    renderPos();
    const qty = await addBeras();
    expect(qty).toHaveValue("1");

    const unitSelect = screen.getByLabelText("Satuan Beras Pandan Wangi");
    expect(unitSelect).toHaveValue("kg");
    fireEvent.change(unitSelect, { target: { value: "sak" } });
    expect(screen.getByLabelText("Kuantitas sak")).toHaveValue("1");
    expect(screen.queryByLabelText("Kuantitas kg")).not.toBeInTheDocument();

    fireEvent.click(
      screen.getByRole("button", { name: "Tambah Beras Pandan Wangi" }),
    );
    expect(
      await screen.findByText("Produk sudah ada di keranjang."),
    ).toBeInTheDocument();
    expect(
      screen.getAllByRole("button", { name: "Hapus Beras Pandan Wangi" }),
    ).toHaveLength(1);

    const outButton = screen.getByRole("button", { name: "Tambah Gula Pasir" });
    expect(outButton).toBeDisabled();
    expect(within(outButton).getByText("Habis di Toko")).toBeInTheDocument();
  });

  it("mengirim payload sale_preview benar, memakai koma desimal, dan mengabaikan respons usang", async () => {
    const pending: Array<{
      resolve: (value: SalePreviewResult) => void;
      reject: (reason?: unknown) => void;
    }> = [];
    mocks.salePreview.mockImplementation(
      () =>
        new Promise<SalePreviewResult>((resolve, reject) => {
          pending.push({ resolve, reject });
        }),
    );

    renderPos();
    const qty = await addBeras();
    await waitFor(() => expect(mocks.salePreview).toHaveBeenCalledTimes(1), {
      timeout: 4000,
    });
    expect(mocks.salePreview).toHaveBeenLastCalledWith({
      lines: [
        {
          productId: "p-1",
          unitId: "kg",
          quantity: "1",
          useWholesale: false,
          discountAmount: "0",
        },
      ],
      customerId: null,
      payment: {
        cashReceived: "0",
        qris: "0",
        transfer: "0",
        credit: "0",
      },
      cashierSession: { cashierSessionId: "cs-1", epoch: 3 },
    });
    expect(screen.getByText("Menghitung…")).toBeInTheDocument();

    fireEvent.change(qty, { target: { value: "1,5" } });
    await waitFor(() => expect(mocks.salePreview).toHaveBeenCalledTimes(2), {
      timeout: 4000,
    });
    expect(
      mocks.salePreview.mock.calls[1][0].lines[0].quantity,
    ).toBe("1.5");

    await act(async () => {
      pending[1].resolve(
        makePreview({
          lines: [{ ...BASE_LINE, quantity: "1.5", lineNet: "18450" }],
          subtotal: "18450",
          payment: {
            ...makePreview().payment!,
            totalFinal: "18500",
            cashDue: "18500",
          },
        }),
      );
      await Promise.resolve();
    });
    const ringkasan = screen.getByLabelText("Ringkasan pembayaran");
    expect(
      await within(ringkasan).findAllByText("Rp18.500"),
    ).not.toHaveLength(0);

    await act(async () => {
      pending[0].resolve(makePreview());
      await Promise.resolve();
    });
    expect(within(ringkasan).getAllByText("Rp18.500").length).toBeGreaterThanOrEqual(2);
    expect(within(ringkasan).queryByText("Rp12.500")).not.toBeInTheDocument();
  });

  it("menampilkan total dari blok payment saat total_final tingkat atas absen", async () => {
    mocks.salePreview.mockResolvedValue(
      makePreview({
        totalFinal: null,
        rounding: null,
        payment: {
          cashReceived: "10000",
          qris: "5000",
          transfer: "0",
          credit: null,
          nonCash: "5000",
          totalFinal: "12500",
          rounding: "200",
          cashDue: "7500",
          change: "2500",
          paymentValid: true,
          paymentIssue: null,
        },
      }),
    );
    renderPos();
    await addBeras();

    const ringkasan = await screen.findByLabelText(
      "Ringkasan pembayaran",
      {},
      { timeout: 4000 },
    );
    expect(within(ringkasan).getByText("Rp12.500")).toBeInTheDocument();
    expect(within(ringkasan).getByText("Rp7.500")).toBeInTheDocument();
    expect(within(ringkasan).getByText("Rp2.500")).toBeInTheDocument();
    expect(
      screen.queryByText("Format total_final dari server tidak valid."),
    ).not.toBeInTheDocument();
  });

  it("menampilkan angka pembayaran dari pratinjau server termasuk kembalian", async () => {
    renderPos();
    await addBeras();
    const ringkasan = await screen.findByLabelText(
      "Ringkasan pembayaran",
      {},
      { timeout: 4000 },
    );
    expect(within(ringkasan).getByText("Rp12.500")).toBeInTheDocument();
    expect(within(ringkasan).getByText("Rp7.500")).toBeInTheDocument();
    expect(within(ringkasan).getAllByText("Rp12.300")).toHaveLength(2);
    expect(within(ringkasan).getByText("Rp10.000")).toBeInTheDocument();
    expect(within(ringkasan).getByText("Rp2.500")).toBeInTheDocument();
    expect(within(ringkasan).getByText("Rp5.000")).toBeInTheDocument();
    expect(
      screen.getByRole("button", { name: "Simpan Transaksi" }),
    ).not.toBeDisabled();
  });

  it("tidak menampilkan kembalian saat payment_valid=false dan menampilkan payment_issue", async () => {
    mocks.salePreview.mockResolvedValue(
      makePreview({
        canCheckout: false,
        payment: {
          ...makePreview().payment!,
          paymentValid: false,
          paymentIssue: {
            code: "PAY01",
            message: "Pembayaran kurang Rp1.000.",
          },
        },
      }),
    );
    renderPos();
    await addBeras();
    const ringkasan = await screen.findByLabelText(
      "Ringkasan pembayaran",
      {},
      { timeout: 4000 },
    );
    expect(within(ringkasan).queryByText("Kembalian")).not.toBeInTheDocument();
    expect(
      within(ringkasan).getByText("Pembayaran kurang Rp1.000."),
    ).toBeInTheDocument();
    expect(
      screen.getByRole("button", {
        name: "Simpan Transaksi (Perbaiki keranjang/pembayaran)",
      }),
    ).toBeDisabled();
  });

  it("menampilkan masalah STK02 inline beserta tautan permintaan stok dan menonaktifkan bayar", async () => {
    mocks.salePreview.mockResolvedValue(
      makePreview({
        canCheckout: false,
        lines: [
          {
            ...BASE_LINE,
            issues: [
              {
                code: "STK02",
                message:
                  "Stok Toko tidak mencukupi. Minta pemindahan dari Gudang.",
              },
            ],
          },
        ],
      }),
    );
    renderPos();
    await addBeras();
    expect(
      await screen.findByText(
        "Stok Toko tidak mencukupi. Minta pemindahan dari Gudang.",
        {},
        { timeout: 4000 },
      ),
    ).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "Ajukan Permintaan Stok" }),
    ).toHaveAttribute("href", "/stok/permintaan");
    expect(
      screen.getByRole("button", {
        name: "Simpan Transaksi (Perbaiki keranjang/pembayaran)",
      }),
    ).toBeDisabled();
  });

  it("memvalidasi kuantitas maksimal tiga angka desimal sebelum pratinjau", async () => {
    renderPos();
    const qty = await addBeras();
    fireEvent.change(qty, { target: { value: "1,2345" } });
    expect(
      await screen.findByText(
        "Kuantitas harus lebih dari 0 dan maksimal tiga angka desimal.",
      ),
    ).toBeInTheDocument();
    expect(
      screen.getByRole("button", {
        name: "Simpan Transaksi (Perbaiki keranjang/pembayaran)",
      }),
    ).toBeDisabled();
    expect(mocks.salePreview).not.toHaveBeenCalled();

    fireEvent.change(qty, { target: { value: "1,5" } });
    await waitFor(
      () =>
        expect(mocks.salePreview).toHaveBeenCalledWith(
          expect.objectContaining({
            lines: [
              expect.objectContaining({ quantity: "1.5", unitId: "kg" }),
            ],
          }),
        ),
      { timeout: 4000 },
    );
  });

  it("mengaktifkan kredit hanya untuk pelanggan terdaftar dan menampilkan banner piutang", async () => {
    mocks.receivableCustomerGet.mockResolvedValue({
      customerId: "c-1",
      customerName: "Ibu Sari",
      outstanding: "50000",
    });
    renderPos();

    const creditRadio = await screen.findByRole("radio", {
      name: "Kredit",
    });
    expect(creditRadio).toBeDisabled();
    expect(
      screen.getByText("Pilih pelanggan terdaftar untuk menjual kredit."),
    ).toBeInTheDocument();

    const customerSelect = await screen.findByLabelText("Pelanggan");
    await waitFor(() => expect(customerSelect).not.toBeDisabled());
    fireEvent.change(customerSelect, { target: { value: "c-1" } });
    expect(
      await screen.findByText("Ibu Sari masih punya piutang Rp50.000"),
    ).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Lihat piutang" })).toHaveAttribute(
      "href",
      "/piutang/c-1",
    );
    expect(screen.getByRole("radio", { name: "Kredit" })).not.toBeDisabled();

    fireEvent.click(screen.getByRole("radio", { name: "Kredit" }));
    fireEvent.change(screen.getByRole("textbox", { name: "Kredit" }), {
      target: { value: "5000" },
    });
    await addBeras();
    await waitFor(
      () =>
        expect(mocks.salePreview).toHaveBeenCalledWith(
          expect.objectContaining({
            customerId: "c-1",
            payment: {
              cashReceived: "0",
              qris: "0",
              transfer: "0",
              credit: "5000",
            },
          }),
        ),
      { timeout: 4000 },
    );
  });

  it("galat layanan piutang tidak merusak POS", async () => {
    mocks.receivableCustomerGet.mockRejectedValue(
      new Error("Layanan piutang sedang gangguan."),
    );
    renderPos();
    const customerSelect = await screen.findByLabelText("Pelanggan");
    await waitFor(() => expect(customerSelect).not.toBeDisabled());
    fireEvent.change(customerSelect, { target: { value: "c-1" } });
    expect(
      await screen.findByText("Layanan piutang sedang gangguan."),
    ).toBeInTheDocument();
    expect(
      screen.getByRole("button", { name: "Coba lagi" }),
    ).toBeInTheDocument();
    await addBeras();
    expect(
      await screen.findByRole("button", { name: "Simpan Transaksi" }, { timeout: 4000 }),
    ).toBeInTheDocument();
  });

  it("menampilkan banner harga di bawah modal tanpa angka modal dan meminta persetujuan persis", async () => {
    const approval: SaleApprovalRequired = {
      action: "BELOW_COST_SALE",
      subject: { product_id: "p-1", line_net: 12300 },
      amount: "12300",
    };
    mocks.salePreview.mockResolvedValue(
      makePreview({
        lines: [{ ...BASE_LINE, belowCost: true }],
        approvalsRequired: [approval],
      }),
    );
    renderPos();
    await addBeras();

    const banner = await screen.findByText(
      "Harga di bawah modal. Perlu persetujuan Pemilik/Admin.",
      {},
      { timeout: 4000 },
    );
    expect(banner).toBeInTheDocument();
    expect(banner.textContent).not.toMatch(/Rp|12\.300|12300|reference_cost/i);

    await openConfirmAndApprove();
    const dialog = await screen.findByRole("dialog", {
      name: "Modal Persetujuan",
    });
    expect(within(dialog).getByTestId("approval-action")).toHaveTextContent(
      "BELOW_COST_SALE",
    );
    expect(within(dialog).getByTestId("approval-amount")).toHaveTextContent(
      "12300",
    );
    expect(
      JSON.parse(within(dialog).getByTestId("approval-subject").textContent!),
    ).toEqual({ product_id: "p-1", line_net: 12300 });

    fireEvent.click(
      within(dialog).getByRole("button", { name: "Setujui Persetujuan" }),
    );
    await waitFor(() => expect(mocks.saleCreate).toHaveBeenCalledTimes(1));
    expect(mocks.saleCreate).toHaveBeenCalledWith({
      lines: [
        {
          productId: "p-1",
          unitId: "kg",
          quantity: "1",
          useWholesale: false,
          discountAmount: "0",
        },
      ],
      customerId: null,
      payment: {
        cashReceived: "0",
        qris: "0",
        transfer: "0",
        credit: "0",
      },
      approvals: {
        discountApprovalId: null,
        belowCostApprovalId: "apr-1",
      },
      idempotencyKey: expect.any(String),
      cashierSession: { cashierSessionId: "cs-1", epoch: 3 },
    });

    expect(
      await screen.findByRole("heading", { name: "Transaksi Tersimpan" }),
    ).toBeInTheDocument();
    expect(screen.getByText("SAL-202612-014")).toBeInTheDocument();
    expect(screen.getByText("Rp12.500")).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "Lihat Detail" }),
    ).toHaveAttribute("href", "/penjualan/sale-1");
  });

  it("memberi diskon hanya pada harga NORMAL dan memakai ulang persetujuan yang masih berlaku", async () => {
    const approval: SaleApprovalRequired = {
      action: "DISCOUNT",
      subject: { product_id: "p-1", discount_amount: 1500 },
      amount: "1500",
    };
    mocks.salePreview.mockResolvedValue(
      makePreview({
        lines: [{ ...BASE_LINE, priceSource: "NORMAL" }],
        approvalsRequired: [approval],
      }),
    );
    mocks.saleCreate
      .mockRejectedValueOnce(new SaleServiceError("Jaringan putus."))
      .mockRejectedValueOnce(
        new SaleServiceError("Persetujuan kedaluwarsa.", "APR03", {
          approval_id: "apr-1",
        }),
      )
      .mockResolvedValueOnce(SAVED);

    renderPos();
    await addBeras();
    const diskonButton = await screen.findByRole(
      "button",
      { name: "Beri Diskon" },
      { timeout: 4000 },
    );
    fireEvent.click(diskonButton);
    fireEvent.change(
      screen.getByLabelText("Diskon (Rp) Beras Pandan Wangi"),
      { target: { value: "1500" } },
    );
    await waitFor(
      () =>
        expect(mocks.salePreview).toHaveBeenLastCalledWith(
          expect.objectContaining({
            lines: [
              expect.objectContaining({
                discountAmount: "1500",
                useWholesale: false,
              }),
            ],
          }),
        ),
      { timeout: 4000 },
    );

    await openConfirmAndApprove();
    fireEvent.click(
      await screen.findByRole("button", { name: "Setujui Persetujuan" }),
    );
    await waitFor(() => expect(mocks.saleCreate).toHaveBeenCalledTimes(1));
    const firstCall = mocks.saleCreate.mock.calls[0][0];

    expect(await screen.findByText("Jaringan putus.")).toBeInTheDocument();
    const retry = screen.getByRole("button", { name: "Coba lagi" });
    expect(screen.queryByRole("dialog", { name: "Modal Persetujuan" })).not.toBeInTheDocument();

    fireEvent.click(retry);
    await waitFor(() => expect(mocks.saleCreate).toHaveBeenCalledTimes(2));
    const secondCall = mocks.saleCreate.mock.calls[1][0];
    expect(secondCall.approvals).toEqual({
      discountApprovalId: "apr-1",
      belowCostApprovalId: null,
    });
    expect(secondCall.idempotencyKey).toBe(firstCall.idempotencyKey);
    expect(
      await screen.findByRole("dialog", { name: "Modal Persetujuan" }),
    ).toBeInTheDocument();

    fireEvent.click(
      within(screen.getByRole("dialog", { name: "Modal Persetujuan" })).getByRole(
        "button",
        { name: "Setujui Persetujuan" },
      ),
    );
    await waitFor(() => expect(mocks.saleCreate).toHaveBeenCalledTimes(3));
    const thirdCall = mocks.saleCreate.mock.calls[2][0];
    expect(thirdCall.approvals.discountApprovalId).toBe("apr-2");
    expect(thirdCall.idempotencyKey).not.toBe(firstCall.idempotencyKey);
    expect(
      await screen.findByRole("heading", { name: "Transaksi Tersimpan" }),
    ).toBeInTheDocument();
  });

  it("mempertahankan input diskon yang sama dan fokusnya saat pratinjau tertunda", async () => {
    const user = userEvent.setup();
    mocks.salePreview
      .mockResolvedValueOnce(makePreview())
      .mockImplementation(() => new Promise<SalePreviewResult>(() => {}));
    renderPos();
    await addBeras();
    const diskonButton = await screen.findByRole(
      "button",
      { name: "Beri Diskon" },
      { timeout: 4000 },
    );
    await user.click(diskonButton);
    const input = screen.getByLabelText("Diskon (Rp) Beras Pandan Wangi");
    await user.click(input);
    await user.clear(input);
    for (const digit of ["1", "5", "0", "0"]) {
      await user.type(input, digit, { skipClick: true });
      expect(
        screen.getByLabelText("Diskon (Rp) Beras Pandan Wangi"),
      ).toBe(input);
      expect(document.activeElement).toBe(input);
    }
    expect(input).toHaveValue("1500");
  });

  it("menyembunyikan dan mengosongkan diskon saat harga terbaru bukan NORMAL", async () => {
    mocks.salePreview.mockImplementation(
      (request: {
        lines: Array<{
          productId: string;
          discountAmount: string;
          useWholesale: boolean;
        }>;
      }) =>
        Promise.resolve(
          makePreview({
            lines: request.lines.map((line) => ({
              ...BASE_LINE,
              productId: line.productId,
              priceSource: line.useWholesale ? "WHOLESALE" : "NORMAL",
              discountAmount: line.discountAmount,
            })),
            approvalsRequired: [],
          }),
        ),
    );
    renderPos();
    await addBeras();
    const diskonButton = await screen.findByRole(
      "button",
      { name: "Beri Diskon" },
      { timeout: 4000 },
    );
    fireEvent.click(diskonButton);
    fireEvent.change(
      screen.getByLabelText("Diskon (Rp) Beras Pandan Wangi"),
      { target: { value: "1500" } },
    );
    await waitFor(
      () =>
        expect(mocks.salePreview).toHaveBeenCalledWith(
          expect.objectContaining({
            lines: [expect.objectContaining({ discountAmount: "1500" })],
          }),
        ),
      { timeout: 4000 },
    );
    fireEvent.click(screen.getByLabelText("Pakai harga grosir"));
    await waitFor(
      () =>
        expect(
          screen.queryByLabelText("Diskon (Rp) Beras Pandan Wangi"),
        ).not.toBeInTheDocument(),
      { timeout: 4000 },
    );
    await waitFor(
      () =>
        expect(mocks.salePreview).toHaveBeenCalledWith(
          expect.objectContaining({
            lines: [
              expect.objectContaining({
                discountAmount: "0",
                useWholesale: true,
              }),
            ],
          }),
        ),
      { timeout: 4000 },
    );
  });

  it("menyimpan tanpa diskon memanggil saleCreate dengan approvals kosong", async () => {
    renderPos();
    await addBeras();
    await openConfirmAndApprove();
    await waitFor(() => expect(mocks.saleCreate).toHaveBeenCalledTimes(1));
    expect(mocks.saleCreate.mock.calls[0][0].approvals).toEqual({
      discountApprovalId: null,
      belowCostApprovalId: null,
    });
  });

  it("mengirim hanya discountApprovalId saat diskon membutuhkan persetujuan", async () => {
    const approval: SaleApprovalRequired = {
      action: "DISCOUNT",
      subject: { product_id: "p-1", discount_amount: 1500 },
      amount: "1500",
    };
    mocks.salePreview.mockResolvedValue(
      makePreview({
        lines: [{ ...BASE_LINE, priceSource: "NORMAL" }],
        approvalsRequired: [approval],
      }),
    );
    renderPos();
    await addBeras();
    const diskonButton = await screen.findByRole(
      "button",
      { name: "Beri Diskon" },
      { timeout: 4000 },
    );
    fireEvent.click(diskonButton);
    fireEvent.change(
      screen.getByLabelText("Diskon (Rp) Beras Pandan Wangi"),
      { target: { value: "1500" } },
    );
    await openConfirmAndApprove();
    fireEvent.click(
      await screen.findByRole("button", { name: "Setujui Persetujuan" }),
    );
    await waitFor(() => expect(mocks.saleCreate).toHaveBeenCalledTimes(1));
    expect(mocks.saleCreate.mock.calls[0][0].approvals).toEqual({
      discountApprovalId: "apr-1",
      belowCostApprovalId: null,
    });
  });

  it("menangani SAL03 dan STK02 dengan memicu pratinjau ulang", async () => {
    mocks.saleCreate.mockRejectedValueOnce(
      new SaleServiceError("Harga berubah, periksa keranjang.", "SAL03"),
    );
    renderPos();
    await addBeras();
    await openConfirmAndApprove();

    expect(
      await screen.findByText("Harga berubah, periksa keranjang."),
    ).toBeInTheDocument();
    await waitFor(() => expect(mocks.salePreview.mock.calls.length).toBeGreaterThanOrEqual(2), {
      timeout: 4000,
    });
    expect(screen.getByLabelText("Kuantitas kg")).toHaveValue("1");

    mocks.saleCreate.mockRejectedValueOnce(
      new SaleServiceError(
        "Stok Toko tidak mencukupi. Minta pemindahan dari Gudang.",
        "STK02",
        { product_id: "p-1" },
      ),
    );
    const saveButton = await screen.findByRole(
      "button",
      { name: "Simpan Transaksi" },
      { timeout: 4000 },
    );
    await waitFor(() => expect(saveButton).not.toBeDisabled());
    fireEvent.click(saveButton);
    fireEvent.click(
      await screen.findByRole("button", { name: "Konfirmasi & Simpan" }),
    );
    expect(
      await screen.findByText("Stok Toko berubah, periksa keranjang."),
    ).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "Ajukan Permintaan Stok" }),
    ).toBeInTheDocument();
    expect(screen.getByLabelText("Kuantitas kg")).toHaveValue("1");
  });

  it("mengosongkan sesi dan menampilkan pemberitahuan saat SES02", async () => {
    mocks.saleCreate.mockRejectedValueOnce(
      new SaleServiceError("Sesi kasir berakhir.", "SES02"),
    );
    renderPos();
    await addBeras();
    await openConfirmAndApprove();

    expect(
      await screen.findByText("Sesi kasir berakhir. Transaksi BELUM tersimpan."),
    ).toBeInTheDocument();
    expect(
      await screen.findByRole("heading", {
        name: "Buka kas terlebih dahulu.",
      }),
    ).toBeInTheDocument();
    expect(
      screen.queryByRole("heading", { name: "Transaksi Tersimpan" }),
    ).not.toBeInTheDocument();
  });

  it("mencegah klik ganda menyimpan transaksi dua kali", async () => {
    let resolveSale: (value: SaleCreateResult) => void = () => undefined;
    mocks.saleCreate.mockImplementation(
      () =>
        new Promise<SaleCreateResult>((resolve) => {
          resolveSale = resolve;
        }),
    );
    renderPos();
    await addBeras();
    const saveButton = await screen.findByRole(
      "button",
      { name: "Simpan Transaksi" },
      { timeout: 4000 },
    );
    await waitFor(() => expect(saveButton).not.toBeDisabled());
    fireEvent.click(saveButton);
    const confirmButton = await screen.findByRole("button", {
      name: "Konfirmasi & Simpan",
    });
    act(() => {
      fireEvent.click(confirmButton);
      fireEvent.click(confirmButton);
    });
    await waitFor(() => expect(mocks.saleCreate).toHaveBeenCalledTimes(1));
    await act(async () => {
      resolveSale(SAVED);
      await Promise.resolve();
    });
    expect(
      await screen.findByRole("heading", { name: "Transaksi Tersimpan" }),
    ).toBeInTheDocument();
    expect(mocks.saleCreate).toHaveBeenCalledTimes(1);
  });

  it("mempertahankan keranjang saat gagal dan mengosongkan hanya setelah sukses dengan kunci baru", async () => {
    mocks.saleCreate.mockRejectedValueOnce(
      new SaleServiceError("Gangguan jaringan."),
    );
    renderPos();
    await addBeras();
    await openConfirmAndApprove();

    expect(await screen.findByText("Gangguan jaringan.")).toBeInTheDocument();
    expect(screen.getByLabelText("Kuantitas kg")).toHaveValue("1");
    const firstKey = mocks.saleCreate.mock.calls[0][0].idempotencyKey;

    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    await waitFor(() => expect(mocks.saleCreate).toHaveBeenCalledTimes(2));
    expect(mocks.saleCreate.mock.calls[1][0].idempotencyKey).toBe(firstKey);

    expect(
      await screen.findByRole("heading", { name: "Transaksi Tersimpan" }),
    ).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Transaksi Baru" }));
    expect(
      await screen.findByText("Keranjang masih kosong."),
    ).toBeInTheDocument();

    await addBeras();
    await openConfirmAndApprove();
    await waitFor(() => expect(mocks.saleCreate).toHaveBeenCalledTimes(3));
    expect(mocks.saleCreate.mock.calls[2][0].idempotencyKey).not.toBe(
      firstKey,
    );
  });

  it("mendaftarkan peringatan beforeunload saat keranjang tidak kosong", async () => {
    renderPos();
    await addBeras();
    const event = new Event("beforeunload", { cancelable: true });
    window.dispatchEvent(event);
    expect(event.defaultPrevented).toBe(true);

    fireEvent.click(
      screen.getByRole("button", { name: "Hapus Beras Pandan Wangi" }),
    );
    const afterRemove = new Event("beforeunload", { cancelable: true });
    window.dispatchEvent(afterRemove);
    expect(afterRemove.defaultPrevented).toBe(false);
  });
});
