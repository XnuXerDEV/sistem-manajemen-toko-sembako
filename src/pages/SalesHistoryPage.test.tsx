import { fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import {
  CashierSessionProvider,
  type ActiveCashierSession,
} from "../components/CashierSessionContext";
import { SaleDetailPage } from "./SaleDetailPage";
import { SalesHistoryPage } from "./SalesHistoryPage";
import type { SaleDetail, SaleListPage } from "../services/saleService";
import type {
  SaleReturnListPage,
  SaleReturnableResult,
  SaleVoidListPage,
  SaleVoidPreviewResult,
} from "../services/saleReturnService";
import {
  isoToDisplayDate,
  shiftIsoDate,
  todayWibIso,
} from "../utils/dates";

const mocks = vi.hoisted(() => {
  class SaleReturnServiceError extends Error {
    code?: string;
    details?: Record<string, unknown>;
    constructor(
      message: string,
      code?: string,
      details?: Record<string, unknown>,
    ) {
      super(message);
      this.name = "SaleReturnServiceError";
      this.code = code;
      this.details = details;
    }
  }
  return {
    SaleReturnServiceError,
    useAuth: vi.fn(),
    saleList: vi.fn(),
    saleGet: vi.fn(),
    saleReturnList: vi.fn(),
    saleReturnableGet: vi.fn(),
    saleVoidPreview: vi.fn(),
    saleVoidList: vi.fn(),
    listCustomers: vi.fn(),
    listCashierProfiles: vi.fn(),
  };
});

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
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
  saleList: mocks.saleList,
  saleGet: mocks.saleGet,
}));
vi.mock("../services/saleReturnService", () => ({
  SaleReturnServiceError: mocks.SaleReturnServiceError,
  saleReturnList: mocks.saleReturnList,
  saleReturnableGet: mocks.saleReturnableGet,
  saleVoidPreview: mocks.saleVoidPreview,
  saleVoidList: mocks.saleVoidList,
}));
vi.mock("../services/customerService", () => ({
  listCustomers: mocks.listCustomers,
}));
vi.mock("../services/profileService", () => ({
  listCashierProfiles: mocks.listCashierProfiles,
}));

const SESSION: ActiveCashierSession = { sessionId: "cs-1", epoch: 7 };
const SESSION_PARAMS = { cashierSessionId: "cs-1", epoch: 7 };

const CUSTOMER = {
  id: "c-1",
  name: "Ibu Sari",
  phone: "0812",
  address: null,
  category: "LANGGANAN" as const,
  is_active: true,
};

const ITEM_BASE = {
  saleId: "sale-1",
  saleNumber: "SAL-202612-014",
  soldAt: "2026-12-16T02:22:00Z",
  status: "POSTED",
  voidNumber: null,
  voidedAt: null,
  voidReason: null,
  voidedBy: null,
  voidedByName: null,
  returnStatus: "NONE" as const,
  returnedTotalAmount: null,
  cashierUserId: "u-k1",
  cashierUserName: "Siti Rahma",
  cashSessionId: "cs-1",
  customerId: null,
  customerName: null,
  totalExact: "12300",
  roundingAmount: "200",
  totalFinal: "12500",
  creditAmount: "0",
  receivableRemaining: null,
  hasDiscount: false,
  hasBelowCost: false,
  cogsAmount: null,
  grossProfit: null,
  cashAmount: null,
  qrisAmount: null,
  transferAmount: null,
};

function page(overrides: Partial<SaleListPage> = {}): SaleListPage {
  return {
    items: [ITEM_BASE],
    total: 1,
    limit: 20,
    offset: 0,
    ...overrides,
  };
}

const CASHIER_DETAIL: SaleDetail = {
  saleId: "sale-1",
  saleNumber: "SAL-202612-014",
  soldAt: "2026-12-16T02:22:00Z",
  status: "POSTED",
  voidNumber: null,
  voidedAt: null,
  voidReason: null,
  voidedBy: null,
  voidedByName: null,
  returnStatus: "NONE",
  cashierUserId: "u-cashier",
  cashierUserName: "Siti Rahma",
  cashSessionId: "cs-1",
  customerId: "c-1",
  customerName: "Ibu Sari",
  subtotal: "12300",
  discountTotal: "1500",
  totalExact: "10800",
  roundingAmount: "0",
  totalFinal: "10800",
  cashReceived: "11000",
  cashDue: "10800",
  changeGiven: "200",
  qrisAmount: "0",
  transferAmount: "0",
  creditAmount: "0",
  receivableId: null,
  receivableRemaining: null,
  receivableStatus: null,
  hasDiscount: true,
  hasBelowCost: true,
  grossProfit: null,
  payments: [
    { method: "CASH", amount: "5800" },
    { method: "QRIS", amount: "5000" },
  ],
  lines: [
    {
      lineNo: 1,
      productId: "p-1",
      sku: "BRG-001",
      productName: "Beras Pandan Wangi",
      unitId: "kg",
      quantity: "1.5",
      baseQuantity: "1.5",
      returnedQuantity: "0",
      priceSource: "NORMAL",
      unitPrice: "7200",
      lineSubtotal: "10800",
      discountAmount: "0",
      lineNet: "10800",
      cogsAmount: null,
      grossProfit: null,
      belowCost: null,
      allocations: [],
    },
  ],
};

const MANAGER_DETAIL: SaleDetail = {
  ...CASHIER_DETAIL,
  grossProfit: "3000",
  payments: [
    { method: "CASH", amount: "10800" },
    { method: "TRANSFER", amount: "0" },
    { method: "CREDIT", amount: "0" },
  ],
  lines: [
    {
      ...CASHIER_DETAIL.lines[0],
      discountAmount: "1500",
      lineNet: "9300",
      cogsAmount: "13950",
      grossProfit: "3000",
      belowCost: true,
      allocations: [
        {
          batchId: "b-1",
          batchCode: "B-0194",
          quantity: "1.5",
          unitCost: "9300",
        },
      ],
    },
  ],
};

const RETURNABLE_ELIGIBLE: SaleReturnableResult = {
  saleId: "sale-1",
  saleNumber: "SAL-202612-014",
  soldAt: "2026-12-16T02:22:00Z",
  status: "POSTED",
  returnDeadline: "2026-12-21",
  eligible: true,
  reasonCode: null,
  items: [
    {
      saleItemId: "si-1",
      lineNo: 1,
      productId: "p-1",
      sku: "BRG-001",
      productName: "Beras Pandan Wangi",
      unitId: "u-kg",
      unitName: "Kilogram",
      quantity: "3",
      returnedQuantity: "0",
      returnableQuantity: "3",
      unitPriceEffective: "15000",
      eligible: true,
      reasonCode: null,
    },
  ],
};

const VOID_PREVIEW_ALLOWED: SaleVoidPreviewResult = {
  saleId: "sale-1",
  saleNumber: "SAL-202612-014",
  soldAt: "2026-12-16T02:22:00Z",
  status: "POSTED",
  totalFinal: "10800",
  cashRefund: "10800",
  nonCashRefund: { qris: "0", transfer: "0" },
  nonCashRefundTotal: "0",
  creditCancelled: "0",
  cashSessionOpen: true,
  cashAvailableOk: true,
  approvalsRequired: [],
  canVoid: true,
  reason: null,
};

function emptyReturnPage(): SaleReturnListPage {
  return { items: [], total: 0, limit: 20, offset: 0 };
}

function emptyVoidPage(): SaleVoidListPage {
  return { items: [], total: 0, limit: 20, offset: 0 };
}

const RETURN_ITEM = {
  returnId: "ret-1",
  returnNumber: "RET-202612-003",
  saleId: "sale-1",
  saleNumber: "SAL-202612-014",
  returnedAt: "2026-12-19T04:15:00Z",
  returnedBy: "u-k2",
  returnedByName: "Budi Santoso",
  refundMethod: "CASH" as const,
  refundTotal: "15000",
  creditReduction: "0",
  payoutAmount: "15000",
  roundingRefunded: "0",
  reason: "Barang rusak kemasan",
  lossAmount: "8000",
};

const RETURN_ITEM_CASHIER = {
  ...RETURN_ITEM,
  lossAmount: null,
};

const VOID_ITEM = {
  voidId: "void-1",
  voidNumber: "VOID-202612-003",
  saleId: "sale-11",
  saleNumber: "SAL-202612-011",
  voidedAt: "2026-12-19T07:10:00Z",
  voidedBy: "u-admin",
  voidedByName: "Admin Rina",
  reason: "Salah input",
  totalFinal: "64000",
  cashRefund: "64000",
  nonCashRefund: "0",
  nonCashRefundQris: "0",
  nonCashRefundTransfer: "0",
  creditCancelled: "0",
  cashSessionId: "cs-1",
  hasApproval: false,
};

function setRole(role: "OWNER" | "ADMIN" | "CASHIER", id = "u-1") {
  mocks.useAuth.mockReturnValue({
    status: "authenticated",
    user: {
      id,
      email: "u@example.test",
      fullName: "Pengguna",
      role,
    },
  });
}

function renderHistory(
  initialPath = "/penjualan",
  session: ActiveCashierSession | null = SESSION,
) {
  return render(
    <CashierSessionProvider initialSession={session}>
      <MemoryRouter initialEntries={[initialPath]}>
        <Routes>
          <Route path="/penjualan" element={<SalesHistoryPage />} />
          <Route path="/kasir" element={<div>HALAMAN KASIR</div>} />
        </Routes>
      </MemoryRouter>
    </CashierSessionProvider>,
  );
}

function renderDetail(
  saleId = "sale-1",
  session: ActiveCashierSession | null = SESSION,
) {
  return render(
    <CashierSessionProvider initialSession={session}>
      <MemoryRouter initialEntries={[`/penjualan/${saleId}`]}>
        <Routes>
          <Route path="/penjualan/:saleId" element={<SaleDetailPage />} />
          <Route path="/penjualan" element={<div>HALAMAN RIWAYAT</div>} />
          <Route path="/kasir" element={<div>HALAMAN KASIR</div>} />
        </Routes>
      </MemoryRouter>
    </CashierSessionProvider>,
  );
}

function rowFor(table: HTMLElement, text: string): HTMLElement {
  const cell = within(table).getByText(text);
  const row = cell.closest("tr");
  if (!row) throw new Error(`Baris untuk ${text} tidak ditemukan.`);
  return row;
}

beforeEach(() => {
  vi.resetAllMocks();
  setRole("CASHIER");
  mocks.saleList.mockResolvedValue(page());
  mocks.saleGet.mockResolvedValue(CASHIER_DETAIL);
  mocks.saleReturnList.mockResolvedValue(emptyReturnPage());
  mocks.saleReturnableGet.mockResolvedValue(RETURNABLE_ELIGIBLE);
  mocks.saleVoidPreview.mockResolvedValue(VOID_PREVIEW_ALLOWED);
  mocks.saleVoidList.mockResolvedValue(emptyVoidPage());
  mocks.listCustomers.mockResolvedValue({
    items: [CUSTOMER],
    total: 1,
    limit: 100,
    offset: 0,
  });
  mocks.listCashierProfiles.mockResolvedValue([
    { userId: "u-k1", fullName: "Siti Rahma" },
  ]);
});

describe("SalesHistoryPage kasir", () => {
  const OWN_SALE = {
    ...ITEM_BASE,
    saleId: "sale-1",
    saleNumber: "SAL-202612-014",
    cashierUserId: "u-1",
    cashierUserName: "Siti Rahma",
    customerId: "c-1",
    customerName: "Ibu Sari",
    creditAmount: "5000",
    receivableRemaining: "5000",
    returnStatus: "PARTIAL" as const,
    returnedTotalAmount: "15000",
    hasBelowCost: true,
  };
  const OTHER_SALE = {
    ...ITEM_BASE,
    saleId: "sale-2",
    saleNumber: "SAL-202612-015",
    cashierUserId: "u-k2",
    cashierUserName: "Budi Santoso",
    customerName: "Pak Andi",
  };
  const OWN_VOIDED_SALE = {
    ...ITEM_BASE,
    saleId: "sale-3",
    saleNumber: "SAL-202612-016",
    cashierUserId: "u-1",
    cashierUserName: "Siti Rahma",
    status: "VOIDED",
    voidNumber: "VOID-202612-001",
    voidedByName: "Admin Rina",
  };

  it("menampilkan semua penjual dalam 7 hari terakhir tanpa biaya, dengan aksi hanya miliknya di tabel dan kartu", async () => {
    mocks.saleList.mockResolvedValue(
      page({
        items: [OWN_SALE, OTHER_SALE, OWN_VOIDED_SALE],
        total: 25,
      }),
    );
    renderHistory();

    expect(
      await screen.findByRole("heading", { name: "Riwayat Penjualan" }),
    ).toBeInTheDocument();
    expect(
      screen.getByText("Menampilkan penjualan 7 hari terakhir"),
    ).toBeInTheDocument();
    expect(mocks.saleList).toHaveBeenCalledWith({
      from: null,
      to: null,
      customerId: null,
      cashierUserId: null,
      limit: 20,
      offset: 0,
    });
    expect(mocks.listCashierProfiles).not.toHaveBeenCalled();
    expect(screen.queryByLabelText("Kasir")).not.toBeInTheDocument();
    expect(screen.getByLabelText("Pelanggan")).toBeInTheDocument();

    const table = screen.getByRole("table");
    for (const heading of [
      "Nomor",
      "Waktu",
      "Kasir",
      "Pelanggan",
      "Total",
      "Tunai",
      "QRIS",
      "Transfer",
      "Kredit",
      "Aksi",
    ]) {
      expect(
        within(table).getByRole("columnheader", { name: heading }),
      ).toBeInTheDocument();
    }
    expect(
      within(table).queryByRole("columnheader", { name: "Laba Kotor" }),
    ).not.toBeInTheDocument();

    const ownRow = rowFor(table, "SAL-202612-014");
    expect(ownRow.textContent).toContain("Kasir: Siti Rahma");
    expect(within(ownRow).getByText("Ibu Sari")).toBeInTheDocument();
    expect(within(ownRow).getByText("Rp12.500")).toBeInTheDocument();
    expect(within(ownRow).getByText("Rp5.000")).toBeInTheDocument();
    expect(within(ownRow).getByText("Retur sebagian")).toBeInTheDocument();
    expect(
      within(ownRow).getByRole("link", { name: "Retur Barang" }),
    ).toHaveAttribute("href", "/penjualan/sale-1/retur");
    expect(
      within(ownRow).getByRole("link", { name: "Batalkan Transaksi" }),
    ).toHaveAttribute("href", "/penjualan/sale-1/batal");
    expect(
      within(ownRow).getByRole("link", { name: /Detail/ }),
    ).toHaveAttribute("href", "/penjualan/sale-1");

    const otherRow = rowFor(table, "SAL-202612-015");
    expect(otherRow.textContent).toContain("Kasir: Budi Santoso");
    expect(
      within(otherRow).queryByRole("link", { name: "Retur Barang" }),
    ).not.toBeInTheDocument();
    expect(
      within(otherRow).queryByRole("link", { name: "Batalkan Transaksi" }),
    ).not.toBeInTheDocument();
    expect(
      within(otherRow).getByRole("link", { name: /Detail/ }),
    ).toHaveAttribute("href", "/penjualan/sale-2");

    const voidedRow = rowFor(table, "SAL-202612-016");
    expect(within(voidedRow).getByText("Dibatalkan")).toBeInTheDocument();
    expect(
      within(voidedRow).queryByRole("link", { name: "Retur Barang" }),
    ).not.toBeInTheDocument();
    expect(
      within(voidedRow).queryByRole("link", { name: "Batalkan Transaksi" }),
    ).not.toBeInTheDocument();

    const cards = screen.getByRole("list");
    const ownCard = within(cards)
      .getByText("SAL-202612-014")
      .closest("li") as HTMLElement;
    expect(ownCard.textContent).toContain("Kasir: Siti Rahma");
    expect(ownCard.textContent).toContain("Pelanggan: Ibu Sari");
    expect(within(ownCard).getByText("Retur sebagian")).toBeInTheDocument();
    expect(within(ownCard).getAllByText("Rp5.000").length).toBeGreaterThanOrEqual(2);
    expect(
      within(ownCard).getByRole("link", { name: "Retur Barang" }),
    ).toHaveAttribute("href", "/penjualan/sale-1/retur");
    expect(
      within(ownCard).getByRole("link", { name: "Batalkan Transaksi" }),
    ).toHaveAttribute("href", "/penjualan/sale-1/batal");

    const otherCard = within(cards)
      .getByText("SAL-202612-015")
      .closest("li") as HTMLElement;
    expect(otherCard.textContent).toContain("Kasir: Budi Santoso");
    expect(
      within(otherCard).queryByRole("link", { name: "Retur Barang" }),
    ).not.toBeInTheDocument();
    expect(
      within(otherCard).queryByRole("link", { name: "Batalkan Transaksi" }),
    ).not.toBeInTheDocument();

    const text = document.body.textContent ?? "";
    expect(text).not.toMatch(/Laba Kotor/);
    expect(text).not.toMatch(/Di bawah modal/);
    expect(text).not.toMatch(/HPP/);
    expect(text).not.toMatch(/Modal Aktual/);
    expect(text).not.toMatch(/Alokasi Batch/);

    const cashierNav = screen.getByRole("navigation", { name: "Menu kasir" });
    expect(
      within(cashierNav).getByRole("link", { name: "Penjualan" }),
    ).toHaveAttribute("href", "/kasir");
    const tabs = screen.getByRole("navigation", {
      name: "Bagian riwayat penjualan",
    });
    expect(
      within(tabs).getByRole("link", { name: "Penjualan" }),
    ).toHaveAttribute("aria-current", "page");
    expect(within(tabs).getByRole("link", { name: "Retur" })).toHaveAttribute(
      "href",
      "/penjualan?tab=retur",
    );
    expect(
      within(tabs).getByRole("link", { name: "Dibatalkan" }),
    ).toHaveAttribute("href", "/penjualan?tab=dibatalkan");

    expect(screen.getByText("Total transaksi:")).toBeInTheDocument();
    expect(screen.getAllByText("25").length).toBeGreaterThanOrEqual(1);
    expect(
      screen.getByText(/Menampilkan 1–3 dari 25 penjualan/),
    ).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /Sebelumnya/ })).toBeDisabled();
    fireEvent.click(screen.getByRole("button", { name: /Berikutnya/ }));
    await waitFor(() =>
      expect(mocks.saleList).toHaveBeenLastCalledWith({
        from: null,
        to: null,
        customerId: null,
        cashierUserId: null,
        limit: 20,
        offset: 20,
      }),
    );
    expect(screen.getByRole("button", { name: /Sebelumnya/ })).not.toBeDisabled();
  });

  it("membatasi filter tanggal kasir ke 7 hari terakhir (min = hari ini-6)", async () => {
    renderHistory();
    await screen.findByRole("table");

    const today = todayWibIso();
    const minDate = shiftIsoDate(today, -6);
    const nativeDates = Array.from(
      document.querySelectorAll<HTMLInputElement>('input[type="date"]'),
    );
    expect(nativeDates).toHaveLength(2);
    for (const input of nativeDates) {
      expect(input).toHaveAttribute("min", minDate);
      expect(input).toHaveAttribute("max", today);
    }

    const yesterday = shiftIsoDate(today, -1);
    fireEvent.change(screen.getByLabelText("Dari tanggal"), {
      target: { value: isoToDisplayDate(yesterday) },
    });
    await waitFor(() =>
      expect(mocks.saleList).toHaveBeenLastCalledWith({
        from: yesterday,
        to: null,
        customerId: null,
        cashierUserId: null,
        limit: 20,
        offset: 0,
      }),
    );

    fireEvent.change(screen.getByLabelText("Dari tanggal"), {
      target: { value: isoToDisplayDate(shiftIsoDate(today, -7)) },
    });
    expect(
      await screen.findByText("Filter tanggal kasir dibatasi 7 hari terakhir."),
    ).toBeInTheDocument();
    expect(
      screen.getByText("Tanggal awal harus berada dalam 7 hari terakhir."),
    ).toBeInTheDocument();
    const callsBeforeReset = mocks.saleList.mock.calls.length;
    expect(mocks.saleList).not.toHaveBeenLastCalledWith(
      expect.objectContaining({ from: shiftIsoDate(today, -7) }),
    );
    expect(mocks.saleList.mock.calls.length).toBe(callsBeforeReset);

    fireEvent.click(screen.getByRole("button", { name: "Reset Filter" }));
    await waitFor(() =>
      expect(mocks.saleList).toHaveBeenLastCalledWith({
        from: null,
        to: null,
        customerId: null,
        cashierUserId: null,
        limit: 20,
        offset: 0,
      }),
    );

    await screen.findByRole("option", { name: "Ibu Sari" });
    fireEvent.change(screen.getByLabelText("Pelanggan"), {
      target: { value: "c-1" },
    });
    await waitFor(() =>
      expect(mocks.saleList).toHaveBeenLastCalledWith({
        from: null,
        to: null,
        customerId: "c-1",
        cashierUserId: null,
        limit: 20,
        offset: 0,
      }),
    );
  });

  it("menampilkan keadaan kosong", async () => {
    mocks.saleList.mockResolvedValue(page({ items: [], total: 0 }));
    renderHistory();
    expect(
      await screen.findByText("Belum ada penjualan dalam 7 hari terakhir."),
    ).toBeInTheDocument();
  });

  it("menampilkan galat dan dapat mencoba lagi", async () => {
    const { SaleServiceError } = await import("../services/saleService");
    mocks.saleList
      .mockRejectedValueOnce(new SaleServiceError("Jaringan putus."))
      .mockResolvedValueOnce(page());
    renderHistory();
    expect(await screen.findByText("Jaringan putus.")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    expect(await screen.findByRole("table")).toBeInTheDocument();
  });

  it("menampilkan pesan ramah saat AUTH2", async () => {
    const { SaleServiceError } = await import("../services/saleService");
    mocks.saleList.mockRejectedValue(
      new SaleServiceError(
        "Kasir hanya boleh melihat penjualan dalam 7 hari terakhir.",
        "AUTH2",
      ),
    );
    renderHistory();
    expect(
      await screen.findByText(
        "Kasir hanya boleh melihat penjualan dalam 7 hari terakhir.",
      ),
    ).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "Ke Halaman Kasir" }),
    ).toHaveAttribute("href", "/kasir");
  });

  it("tab Retur menampilkan retur semua penjual tanpa kerugian/batch di tabel dan kartu", async () => {
    mocks.saleReturnList.mockResolvedValue({
      items: [RETURN_ITEM_CASHIER],
      total: 1,
      limit: 20,
      offset: 0,
    });
    renderHistory("/penjualan?tab=retur");

    expect(
      await screen.findByText("Menampilkan penjualan 7 hari terakhir"),
    ).toBeInTheDocument();
    expect(mocks.saleReturnList).toHaveBeenCalledWith({
      from: null,
      to: null,
      limit: 20,
      offset: 0,
      cashierSession: SESSION_PARAMS,
    });
    const table = screen.getByRole("table");
    for (const heading of [
      "Nomor",
      "Penjualan",
      "Waktu",
      "Oleh",
      "Nilai",
      "Metode",
      "Piutang dikurangi",
      "Dibayar keluar",
      "Aksi",
    ]) {
      expect(
        within(table).getByRole("columnheader", { name: heading }),
      ).toBeInTheDocument();
    }
    expect(
      within(table).queryByRole("columnheader", { name: "Kerugian" }),
    ).not.toBeInTheDocument();
    expect(within(table).getByText("Budi Santoso")).toBeInTheDocument();
    expect(
      within(table).getAllByText("Rp15.000").length,
    ).toBeGreaterThanOrEqual(2);
    expect(
      within(table).getByRole("link", { name: "RET-202612-003" }),
    ).toHaveAttribute("href", "/penjualan/retur/ret-1");
    expect(
      within(table).getByRole("link", { name: "SAL-202612-014" }),
    ).toHaveAttribute("href", "/penjualan/sale-1");
    expect(
      within(table).getByRole("link", { name: /Detail/ }),
    ).toHaveAttribute("href", "/penjualan/retur/ret-1");

    const cards = screen.getByRole("list");
    const card = within(cards)
      .getByText("RET-202612-003")
      .closest("li") as HTMLElement;
    expect(card.textContent).toContain("Budi Santoso");
    expect(card.textContent).toContain("Tunai");
    expect(within(card).getAllByText("Rp15.000").length).toBeGreaterThanOrEqual(1);
    expect(
      within(card).getByRole("link", { name: /Detail/ }),
    ).toHaveAttribute("href", "/penjualan/retur/ret-1");

    expect(screen.queryByText(/Kerugian/)).not.toBeInTheDocument();
    expect(screen.queryByText(/B-0194/)).not.toBeInTheDocument();
    expect(screen.queryByText(/HPP|Alokasi Batch/i)).not.toBeInTheDocument();
  });

  it("tab Retur kasir tanpa sesi perangkat meminta mulai sesi kasir", async () => {
    renderHistory("/penjualan?tab=retur", null);
    expect(
      await screen.findByText("Sesi kasir belum aktif"),
    ).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "Ke Halaman Kasir" }),
    ).toHaveAttribute("href", "/kasir");
    expect(mocks.saleReturnList).not.toHaveBeenCalled();
  });

  it("tab Retur menampilkan kosong, galat + coba lagi, dan AUTH2", async () => {
    mocks.saleReturnList.mockResolvedValueOnce(emptyReturnPage());
    const first = renderHistory("/penjualan?tab=retur");
    expect(await screen.findByText("Belum ada retur.")).toBeInTheDocument();
    first.unmount();

    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleReturnList
      .mockRejectedValueOnce(
        new SaleReturnServiceError("Gagal memuat data retur.", "MD02"),
      )
      .mockResolvedValueOnce({
        items: [RETURN_ITEM_CASHIER],
        total: 1,
        limit: 20,
        offset: 0,
      });
    const second = renderHistory("/penjualan?tab=retur");
    expect(
      await screen.findByText("Gagal memuat data retur."),
    ).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    expect(await screen.findByRole("table")).toBeInTheDocument();
    second.unmount();

    mocks.saleReturnList.mockRejectedValue(
      new SaleReturnServiceError(
        "Kasir hanya boleh melihat retur penjualan dalam 7 hari terakhir.",
        "AUTH2",
      ),
    );
    renderHistory("/penjualan?tab=retur");
    expect(
      await screen.findByText(
        "Kasir hanya boleh melihat retur penjualan dalam 7 hari terakhir.",
      ),
    ).toBeInTheDocument();
  });

  it("tab Dibatalkan menampilkan pembatalan semua penjual di tabel dan kartu", async () => {
    mocks.saleVoidList.mockResolvedValue({
      items: [VOID_ITEM],
      total: 1,
      limit: 20,
      offset: 0,
    });
    renderHistory("/penjualan?tab=dibatalkan");

    expect(
      await screen.findByRole("heading", { name: "Riwayat Penjualan" }),
    ).toBeInTheDocument();
    expect(mocks.saleVoidList).toHaveBeenCalledWith({
      from: null,
      to: null,
      limit: 20,
      offset: 0,
      cashierSession: SESSION_PARAMS,
    });
    const table = screen.getByRole("table");
    for (const heading of [
      "Nomor",
      "Penjualan",
      "Waktu",
      "Oleh",
      "Nilai",
      "Alasan",
      "Aksi",
    ]) {
      expect(
        within(table).getByRole("columnheader", { name: heading }),
      ).toBeInTheDocument();
    }
    expect(within(table).getByText("Admin Rina")).toBeInTheDocument();
    expect(within(table).getByText("Salah input")).toBeInTheDocument();
    expect(within(table).getByText("Rp64.000")).toBeInTheDocument();
    expect(
      within(table).getByRole("link", { name: /Detail/ }),
    ).toHaveAttribute("href", "/penjualan/dibatalkan/void-1");

    const cards = screen.getByRole("list");
    const card = within(cards)
      .getByText("VOID-202612-003")
      .closest("li") as HTMLElement;
    expect(card.textContent).toContain("Oleh Admin Rina");
    expect(card.textContent).toContain("Alasan: Salah input");
    expect(within(card).getAllByText("Rp64.000").length).toBeGreaterThanOrEqual(1);
    expect(
      within(card).getByRole("link", { name: /Detail/ }),
    ).toHaveAttribute("href", "/penjualan/dibatalkan/void-1");
  });

  it("tab Dibatalkan menampilkan kosong, galat + coba lagi, dan sesi wajib", async () => {
    mocks.saleVoidList.mockResolvedValueOnce({
      items: [],
      total: 0,
      limit: 20,
      offset: 0,
    });
    const first = renderHistory("/penjualan?tab=dibatalkan");
    expect(
      await screen.findByText("Belum ada transaksi dibatalkan."),
    ).toBeInTheDocument();
    first.unmount();

    renderHistory("/penjualan?tab=dibatalkan", null);
    expect(
      await screen.findByText("Sesi kasir belum aktif"),
    ).toBeInTheDocument();
    expect(mocks.saleVoidList).toHaveBeenCalledTimes(1);
  });
});

describe("SalesHistoryPage admin", () => {
  const ADMIN_SALE_1 = {
    ...ITEM_BASE,
    creditAmount: "5000",
    grossProfit: "3500",
    cashierUserName: "Siti Rahma",
    hasBelowCost: true,
  };
  const ADMIN_SALE_2 = {
    ...ITEM_BASE,
    saleId: "sale-2",
    saleNumber: "SAL-202612-015",
    grossProfit: "1000",
    customerName: "Ibu Sari",
    status: "VOIDED",
    voidNumber: "VOID-202612-001",
  };

  it("menampilkan tabel dan kartu dengan filter tanggal, kasir, pelanggan, dan total keseluruhan", async () => {
    setRole("OWNER");
    mocks.saleList.mockResolvedValue(
      page({
        items: [ADMIN_SALE_1, ADMIN_SALE_2],
        total: 25,
      }),
    );
    renderHistory();

    expect(
      await screen.findByText("Semua transaksi penjualan toko."),
    ).toBeInTheDocument();
    expect(await screen.findByText("25")).toBeInTheDocument();
    const table = screen.getByRole("table");
    for (const heading of [
      "Nomor",
      "Waktu",
      "Kasir",
      "Pelanggan",
      "Total",
      "Tunai",
      "QRIS",
      "Transfer",
      "Kredit",
      "Laba Kotor",
      "Aksi",
    ]) {
      expect(
        within(table).getByRole("columnheader", { name: heading }),
      ).toBeInTheDocument();
    }
    expect(within(table).getAllByText("—")).toHaveLength(6);
    expect(within(table).getByText("Rp3.500")).toBeInTheDocument();
    expect(within(table).getByText("Rp5.000")).toBeInTheDocument();
    expect(within(table).getByText("SAL-202612-015")).toBeInTheDocument();
    expect(within(table).getByText("Dibatalkan")).toBeInTheDocument();
    expect(
      within(table)
        .getByRole("link", { name: "SAL-202612-014" })
        .getAttribute("href"),
    ).toBe("/penjualan/sale-1");

    // Admin/Pemilik tetap melihat aksi Retur/Batalkan untuk penjualan POSTED
    // milik kasir lain, tetapi tidak untuk transaksi yang sudah dibatalkan.
    const postedRow = rowFor(table, "SAL-202612-014");
    expect(
      within(postedRow).getByRole("link", { name: "Retur Barang" }),
    ).toHaveAttribute("href", "/penjualan/sale-1/retur");
    expect(
      within(postedRow).getByRole("link", { name: "Batalkan Transaksi" }),
    ).toHaveAttribute("href", "/penjualan/sale-1/batal");
    const voidedRow = rowFor(table, "SAL-202612-015");
    expect(
      within(voidedRow).queryByRole("link", { name: "Retur Barang" }),
    ).not.toBeInTheDocument();
    expect(
      within(voidedRow).queryByRole("link", { name: "Batalkan Transaksi" }),
    ).not.toBeInTheDocument();

    const cards = screen.getByRole("list");
    const firstCard = within(cards)
      .getByText("SAL-202612-014")
      .closest("li") as HTMLElement;
    expect(firstCard.textContent).toContain("Kasir: Siti Rahma");
    expect(within(firstCard).getByText("Di bawah modal")).toBeInTheDocument();
    expect(within(firstCard).getByText("Laba Kotor")).toBeInTheDocument();
    expect(
      within(firstCard).getByRole("link", { name: "Retur Barang" }),
    ).toHaveAttribute("href", "/penjualan/sale-1/retur");

    await screen.findByRole("option", { name: "Siti Rahma" });
    fireEvent.change(screen.getByLabelText("Dari tanggal"), {
      target: { value: "01-12-2026" },
    });
    await waitFor(() =>
      expect(mocks.saleList).toHaveBeenLastCalledWith(
        expect.objectContaining({ from: "2026-12-01", offset: 0 }),
      ),
    );
    fireEvent.change(screen.getByLabelText("Sampai tanggal"), {
      target: { value: "15-12-2026" },
    });
    await waitFor(() =>
      expect(mocks.saleList).toHaveBeenLastCalledWith(
        expect.objectContaining({ to: "2026-12-15" }),
      ),
    );
    fireEvent.change(screen.getByLabelText("Kasir"), {
      target: { value: "u-k1" },
    });
    await waitFor(() =>
      expect(mocks.saleList).toHaveBeenLastCalledWith(
        expect.objectContaining({ cashierUserId: "u-k1" }),
      ),
    );
    fireEvent.change(screen.getByLabelText("Pelanggan"), {
      target: { value: "c-1" },
    });
    await waitFor(() =>
      expect(mocks.saleList).toHaveBeenLastCalledWith(
        expect.objectContaining({ customerId: "c-1" }),
      ),
    );

    fireEvent.click(screen.getByRole("button", { name: "Reset Filter" }));
    await waitFor(() =>
      expect(mocks.saleList).toHaveBeenLastCalledWith({
        from: null,
        to: null,
        customerId: null,
        cashierUserId: null,
        limit: 20,
        offset: 0,
      }),
    );
  });

  it("memvalidasi rentang tanggal terbalik dan menampilkan paginasi admin", async () => {
    setRole("ADMIN");
    mocks.saleList.mockResolvedValue(page({ total: 25 }));
    renderHistory();
    await screen.findByRole("table");

    fireEvent.click(screen.getByRole("button", { name: /Berikutnya/ }));
    await waitFor(() =>
      expect(mocks.saleList).toHaveBeenLastCalledWith(
        expect.objectContaining({ limit: 20, offset: 20 }),
      ),
    );

    fireEvent.change(screen.getByLabelText("Dari tanggal"), {
      target: { value: "10-12-2026" },
    });
    fireEvent.change(screen.getByLabelText("Sampai tanggal"), {
      target: { value: "01-12-2026" },
    });
    expect(
      await screen.findByText("Tanggal awal tidak boleh setelah tanggal akhir."),
    ).toBeInTheDocument();
  });

  it("menampilkan keadaan kosong dan galat opsi filter", async () => {
    setRole("ADMIN");
    mocks.saleList.mockResolvedValue(page({ items: [], total: 0 }));
    mocks.listCustomers.mockRejectedValue(
      new Error("Gagal memuat daftar pelanggan."),
    );
    mocks.listCashierProfiles.mockRejectedValue(
      new Error("Gagal memuat daftar kasir."),
    );
    renderHistory();
    expect(await screen.findByText("Belum ada penjualan.")).toBeInTheDocument();
    expect(
      await screen.findByText("Gagal memuat daftar pelanggan."),
    ).toBeInTheDocument();
  });

  it("menampilkan galat dan dapat mencoba lagi saat memuat daftar", async () => {
    setRole("ADMIN");
    const { SaleServiceError } = await import("../services/saleService");
    mocks.saleList
      .mockRejectedValueOnce(new SaleServiceError("Server sibuk."))
      .mockResolvedValueOnce(page());
    renderHistory();
    expect(await screen.findByText("Server sibuk.")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    expect(await screen.findByRole("table")).toBeInTheDocument();
  });

  it("tab Retur admin menampilkan tabel dan kartu lengkap dengan kerugian, filter tanggal, dan detail", async () => {
    setRole("ADMIN");
    mocks.saleReturnList.mockResolvedValue({
      items: [RETURN_ITEM],
      total: 1,
      limit: 20,
      offset: 0,
    });
    renderHistory("/penjualan?tab=retur");

    expect(
      await screen.findAllByText("RET-202612-003"),
    ).not.toHaveLength(0);
    expect(mocks.saleReturnList).toHaveBeenCalledWith({
      from: null,
      to: null,
      limit: 20,
      offset: 0,
    });
    expect(mocks.listCustomers).not.toHaveBeenCalled();
    const table = screen.getByRole("table");
    for (const heading of [
      "Nomor",
      "Penjualan",
      "Waktu",
      "Oleh",
      "Nilai",
      "Metode",
      "Piutang dikurangi",
      "Dibayar keluar",
      "Kerugian",
      "Aksi",
    ]) {
      expect(
        within(table).getByRole("columnheader", { name: heading }),
      ).toBeInTheDocument();
    }
    expect(within(table).getByText("Rp8.000")).toBeInTheDocument();
    expect(
      within(table).getByRole("link", { name: "RET-202612-003" }),
    ).toHaveAttribute("href", "/penjualan/retur/ret-1");
    expect(
      within(table).getByRole("link", { name: "SAL-202612-014" }),
    ).toHaveAttribute("href", "/penjualan/sale-1");
    expect(
      within(table).getByRole("link", { name: /Detail/ }),
    ).toHaveAttribute("href", "/penjualan/retur/ret-1");

    const cards = screen.getByRole("list");
    const card = within(cards)
      .getByText("RET-202612-003")
      .closest("li") as HTMLElement;
    expect(within(card).getByText("Kerugian")).toBeInTheDocument();
    expect(within(card).getByText("Rp8.000")).toBeInTheDocument();
    expect(
      within(card).getByRole("link", { name: /Detail/ }),
    ).toHaveAttribute("href", "/penjualan/retur/ret-1");

    fireEvent.change(screen.getByLabelText("Dari tanggal"), {
      target: { value: "01-12-2026" },
    });
    await waitFor(() =>
      expect(mocks.saleReturnList).toHaveBeenLastCalledWith({
        from: "2026-12-01",
        to: null,
        limit: 20,
        offset: 0,
      }),
    );
  });

  it("tab Retur admin menampilkan kosong dan galat + coba lagi", async () => {
    setRole("OWNER");
    mocks.saleReturnList.mockResolvedValueOnce({
      items: [],
      total: 0,
      limit: 20,
      offset: 0,
    });
    const first = renderHistory("/penjualan?tab=retur");
    expect(await screen.findByText("Belum ada retur.")).toBeInTheDocument();
    first.unmount();

    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleReturnList
      .mockRejectedValueOnce(
        new SaleReturnServiceError("Gagal memuat daftar retur."),
      )
      .mockResolvedValueOnce({
        items: [RETURN_ITEM],
        total: 1,
        limit: 20,
        offset: 0,
      });
    renderHistory("/penjualan?tab=retur");
    expect(
      await screen.findByText("Gagal memuat daftar retur."),
    ).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    expect(await screen.findByRole("table")).toBeInTheDocument();
  });

  it("tab Dibatalkan admin menampilkan tabel dan kartu, filter tanggal, kosong, dan galat", async () => {
    setRole("ADMIN");
    mocks.saleVoidList.mockResolvedValueOnce({
      items: [VOID_ITEM],
      total: 1,
      limit: 20,
      offset: 0,
    });
    const first = renderHistory("/penjualan?tab=dibatalkan");
    expect(
      await screen.findAllByText("VOID-202612-003"),
    ).not.toHaveLength(0);
    expect(mocks.saleVoidList).toHaveBeenCalledWith({
      from: null,
      to: null,
      limit: 20,
      offset: 0,
    });
    const table = screen.getByRole("table");
    for (const heading of [
      "Nomor",
      "Penjualan",
      "Waktu",
      "Oleh",
      "Nilai",
      "Alasan",
      "Aksi",
    ]) {
      expect(
        within(table).getByRole("columnheader", { name: heading }),
      ).toBeInTheDocument();
    }
    expect(within(table).getByText("Salah input")).toBeInTheDocument();
    expect(
      within(table).getByRole("link", { name: /Detail/ }),
    ).toHaveAttribute("href", "/penjualan/dibatalkan/void-1");

    const cards = screen.getByRole("list");
    const card = within(cards)
      .getByText("VOID-202612-003")
      .closest("li") as HTMLElement;
    expect(card.textContent).toContain("Oleh Admin Rina");
    expect(card.textContent).toContain("Alasan: Salah input");
    expect(
      within(card).getByRole("link", { name: /Detail/ }),
    ).toHaveAttribute("href", "/penjualan/dibatalkan/void-1");

    fireEvent.change(screen.getByLabelText("Sampai tanggal"), {
      target: { value: "20-12-2026" },
    });
    await waitFor(() =>
      expect(mocks.saleVoidList).toHaveBeenLastCalledWith({
        from: null,
        to: "2026-12-20",
        limit: 20,
        offset: 0,
      }),
    );
    first.unmount();

    mocks.saleVoidList.mockResolvedValueOnce({
      items: [],
      total: 0,
      limit: 20,
      offset: 0,
    });
    const second = renderHistory("/penjualan?tab=dibatalkan");
    expect(
      await screen.findByText("Belum ada transaksi dibatalkan."),
    ).toBeInTheDocument();
    second.unmount();

    mocks.saleVoidList.mockRejectedValue(
      new Error("Gagal memuat daftar pembatalan."),
    );
    renderHistory("/penjualan?tab=dibatalkan");
    expect(
      await screen.findByText("Gagal memuat daftar pembatalan."),
    ).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Coba lagi" })).toBeInTheDocument();
  });

  it("kasir berpindah tab lewat tautan tab tanpa menu baru", async () => {
    mocks.saleReturnList.mockResolvedValue({
      items: [RETURN_ITEM_CASHIER],
      total: 1,
      limit: 20,
      offset: 0,
    });
    renderHistory();
    await screen.findAllByText("SAL-202612-014");
    fireEvent.click(screen.getByRole("link", { name: "Retur" }));
    expect(
      await screen.findAllByText("RET-202612-003"),
    ).not.toHaveLength(0);
    expect(mocks.saleReturnList).toHaveBeenCalledWith({
      from: null,
      to: null,
      limit: 20,
      offset: 0,
      cashierSession: SESSION_PARAMS,
    });
    expect(
      screen.getByRole("link", { name: "Retur" }),
    ).toHaveAttribute("aria-current", "page");
  });
});

describe("SaleDetailPage", () => {
  it("kasir membuka detail penjualan penjual lain dalam 7 hari tanpa data modal, laba, atau alokasi batch", async () => {
    renderDetail();
    expect(
      await screen.findByRole("heading", { name: "Detail Penjualan" }),
    ).toBeInTheDocument();
    expect(mocks.saleGet).toHaveBeenCalledWith("sale-1");
    expect(screen.getAllByText("SAL-202612-014").length).toBeGreaterThanOrEqual(2);
    expect(screen.getByText(/16-12-2026, 09:22 WIB/)).toBeInTheDocument();
    expect(screen.getByText("Beras Pandan Wangi")).toBeInTheDocument();
    expect(screen.getByText("BRG-001 · 1,5")).toBeInTheDocument();
    expect(screen.getByText("Diskon disetujui")).toBeInTheDocument();
    expect(screen.getByText("Di bawah modal")).toBeInTheDocument();
    expect(screen.getAllByText("Tunai").length).toBeGreaterThanOrEqual(1);
    expect(screen.getAllByText("QRIS").length).toBeGreaterThanOrEqual(2);
    expect(screen.getAllByText("Rp10.800").length).toBeGreaterThanOrEqual(1);
    expect(screen.getByText("Selesai")).toBeInTheDocument();
    expect(screen.getByRole("heading", { name: "Retur Terkait" })).toBeInTheDocument();
    expect(screen.getByText("Diretur")).toBeInTheDocument();
    expect(mocks.saleReturnList).toHaveBeenCalledWith({
      saleId: "sale-1",
      limit: 50,
      offset: 0,
      cashierSession: SESSION_PARAMS,
    });

    const text = document.body.textContent ?? "";
    expect(text).not.toMatch(/cogs/i);
    expect(text).not.toMatch(/profit/i);
    expect(text).not.toMatch(/allocations/i);
    expect(text).not.toMatch(/Modal Aktual/);
    expect(text).not.toMatch(/Laba Kotor/);
    expect(text).not.toMatch(/Alokasi Batch/);
    expect(text).not.toMatch(/Kerugian/);
    expect(text).not.toMatch(/HPP/);
    // Penjualan milik kasir lain: tombol aksi disembunyikan.
    expect(
      screen.queryByRole("link", { name: "Retur Barang" }),
    ).not.toBeInTheDocument();
    expect(
      screen.queryByRole("link", { name: "Batalkan Transaksi" }),
    ).not.toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "Kembali ke Riwayat" }),
    ).toHaveAttribute("href", "/penjualan");
  });

  it("kasir tanpa sesi perangkat melihat permintaan mulai sesi kasir", async () => {
    renderDetail("sale-1", null);
    expect(
      await screen.findByText("Sesi kasir belum aktif"),
    ).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "Ke Halaman Kasir" }),
    ).toHaveAttribute("href", "/kasir");
    expect(mocks.saleGet).not.toHaveBeenCalled();
  });

  it("kasir pemilik penjualan melihat tombol Retur Barang dan Batalkan Transaksi", async () => {
    mocks.saleGet.mockResolvedValue({
      ...CASHIER_DETAIL,
      cashierUserId: "u-1",
    });
    renderDetail();
    expect(
      await screen.findByRole("link", { name: "Retur Barang" }),
    ).toHaveAttribute("href", "/penjualan/sale-1/retur");
    expect(
      screen.getByRole("link", { name: "Batalkan Transaksi" }),
    ).toHaveAttribute("href", "/penjualan/sale-1/batal");
    expect(mocks.saleReturnableGet).toHaveBeenCalledWith("sale-1", SESSION_PARAMS);
    expect(mocks.saleVoidPreview).toHaveBeenCalledWith("sale-1", SESSION_PARAMS);
  });

  it("menonaktifkan tombol aksi dengan alasan sesuai server", async () => {
    mocks.saleGet.mockResolvedValue({
      ...CASHIER_DETAIL,
      cashierUserId: "u-1",
    });
    mocks.saleReturnableGet.mockResolvedValue({
      ...RETURNABLE_ELIGIBLE,
      eligible: false,
      reasonCode: "RET01",
    });
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleVoidPreview.mockRejectedValue(
      new SaleReturnServiceError(
        "Transaksi sudah pernah diretur. Gunakan retur untuk sisanya.",
        "SAL02",
        { reason: "HAS_RETURNS" },
      ),
    );
    renderDetail();
    expect(
      await screen.findByText(
        "Retur melewati batas 5 hari kalender sejak tanggal penjualan.",
      ),
    ).toBeInTheDocument();
    expect(
      await screen.findByText(
        "Transaksi sudah pernah diretur. Gunakan retur untuk sisanya.",
      ),
    ).toBeInTheDocument();
    expect(
      screen.queryByRole("link", { name: "Retur Barang" }),
    ).not.toBeInTheDocument();
    expect(
      screen.queryByRole("link", { name: "Batalkan Transaksi" }),
    ).not.toBeInTheDocument();
  });

  it("menonaktifkan tombol batal untuk alasan kas CSH03 dan menampilkan pesan server", async () => {
    mocks.saleGet.mockResolvedValue({
      ...CASHIER_DETAIL,
      cashierUserId: "u-1",
    });
    mocks.saleVoidPreview.mockResolvedValue({
      ...VOID_PREVIEW_ALLOWED,
      canVoid: false,
      reason: "CSH03",
      cashSessionOpen: false,
    });
    renderDetail();
    expect(
      await screen.findByText("Buka kas terlebih dahulu."),
    ).toBeInTheDocument();
    expect(
      screen.queryByRole("link", { name: "Batalkan Transaksi" }),
    ).not.toBeInTheDocument();
  });

  it("owner/admin melihat modal aktual, laba kotor, alokasi batch, dan tombol aksi", async () => {
    setRole("OWNER");
    mocks.saleGet.mockResolvedValue(MANAGER_DETAIL);
    renderDetail("sale-1", null);

    expect(
      await screen.findByRole(
        "heading",
        { name: "Detail Penjualan" },
        { timeout: 3000 },
      ),
    ).toBeInTheDocument();
    expect(screen.getByText("Modal Aktual (HPP FIFO)")).toBeInTheDocument();
    expect(screen.getByText("HPP Penjualan (Tetap)")).toBeInTheDocument();
    expect(screen.getAllByText("Rp13.950").length).toBeGreaterThanOrEqual(1);
    expect(screen.getByText("Laba Kotor (Tetap)")).toBeInTheDocument();
    expect(screen.getAllByText("Rp3.000").length).toBeGreaterThanOrEqual(2);
    expect(screen.getByText("Alokasi Batch")).toBeInTheDocument();
    expect(screen.getByText("B-0194")).toBeInTheDocument();
    expect(screen.getByText(/1,5 @ Rp9\.300/)).toBeInTheDocument();
    expect(screen.getByText("Diskon disetujui")).toBeInTheDocument();
    expect(screen.getAllByText("Di bawah modal").length).toBeGreaterThanOrEqual(1);
    expect(screen.getAllByText("Transfer").length).toBeGreaterThanOrEqual(2);
    expect(screen.getAllByText("Kredit").length).toBeGreaterThanOrEqual(2);
    expect(mocks.saleReturnList).toHaveBeenCalledWith({
      saleId: "sale-1",
      limit: 50,
      offset: 0,
      cashierSession: null,
    });
    expect(mocks.saleReturnableGet).toHaveBeenCalledWith("sale-1", null);
    expect(mocks.saleVoidPreview).toHaveBeenCalledWith("sale-1", null);
    expect(
      await screen.findByRole(
        "link",
        { name: "Retur Barang" },
        { timeout: 3000 },
      ),
    ).toHaveAttribute("href", "/penjualan/sale-1/retur");
    expect(
      screen.getByRole("link", { name: "Batalkan Transaksi" }),
    ).toHaveAttribute("href", "/penjualan/sale-1/batal");
  });

  it("owner/admin melihat lencana kerugian dan daftar retur terkait yang dapat dibuka", async () => {
    setRole("ADMIN");
    mocks.saleGet.mockResolvedValue({
      ...MANAGER_DETAIL,
      returnStatus: "PARTIAL",
    });
    mocks.saleReturnList.mockResolvedValue({
      items: [{ ...RETURN_ITEM, lossAmount: "8000" }],
      total: 1,
      limit: 50,
      offset: 0,
    });
    renderDetail("sale-1", null);

    expect(
      await screen.findByText("Barang tidak layak: kerugian Rp8.000"),
    ).toBeInTheDocument();
    expect(
      await screen.findByRole("link", { name: "RET-202612-003" }),
    ).toHaveAttribute("href", "/penjualan/retur/ret-1");
    expect(screen.getAllByText("Rp15.000").length).toBeGreaterThanOrEqual(2);
    expect(screen.getByText("Retur sebagian")).toBeInTheDocument();
    expect(screen.queryByText("Belum ada retur untuk penjualan ini.")).not.toBeInTheDocument();
  });

  it("menampilkan lencana status untuk retur sebagian, retur penuh, dan dibatalkan", async () => {
    setRole("OWNER");
    const cases: Array<{
      label: string;
      detail: Partial<SaleDetail>;
    }> = [
      { label: "Retur sebagian", detail: { returnStatus: "PARTIAL" } },
      { label: "Retur penuh", detail: { returnStatus: "FULL" } },
    ];
    for (const item of cases) {
      mocks.saleGet.mockResolvedValue({ ...MANAGER_DETAIL, ...item.detail });
      const view = renderDetail("sale-1", null);
      expect(
        await screen.findAllByText(item.label),
      ).toHaveLength(1);
      view.unmount();
    }

    mocks.saleGet.mockResolvedValue({
      ...MANAGER_DETAIL,
      status: "VOIDED",
      returnStatus: "NONE",
      voidNumber: "VOID-202612-003",
      voidedAt: "2026-12-19T07:10:00Z",
      voidReason: "Salah input",
      voidedBy: "u-admin",
      voidedByName: "Admin Rina",
    });
    renderDetail("sale-1", null);
    expect(await screen.findByText("DIBATALKAN")).toBeInTheDocument();
    expect(screen.getByText("VOID-202612-003")).toBeInTheDocument();
    expect(screen.getByText("Dibatalkan", { selector: "span" })).toBeInTheDocument();
    const text = document.body.textContent ?? "";
    expect(text).toMatch(/19-12-2026, 14:10 WIB/);
    expect(text).toMatch(/oleh Admin Rina/);
    expect(text).toMatch(/alasan: Salah input/);
    expect(text).toMatch(/Angka transaksi asli tetap tersimpan/);
    expect(
      screen.queryByRole("link", { name: "Retur Barang" }),
    ).not.toBeInTheDocument();
    expect(
      screen.queryByRole("link", { name: "Batalkan Transaksi" }),
    ).not.toBeInTheDocument();
    expect(screen.queryByText("Tindakan")).not.toBeInTheDocument();
  });

  it("menampilkan galat dan dapat mencoba lagi", async () => {
    const { SaleServiceError } = await import("../services/saleService");
    mocks.saleGet
      .mockRejectedValueOnce(new SaleServiceError("Gagal memuat detail."))
      .mockResolvedValueOnce(CASHIER_DETAIL);
    renderDetail();
    expect(await screen.findByText("Gagal memuat detail.")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    expect(await screen.findByText("Beras Pandan Wangi")).toBeInTheDocument();
  });

  it("menampilkan galat retur terkait dengan tombol coba lagi", async () => {
    mocks.saleReturnList
      .mockRejectedValueOnce(new Error("Gagal memuat retur terkait."))
      .mockResolvedValueOnce(emptyReturnPage());
    renderDetail();
    expect(
      await screen.findByText("Gagal memuat retur terkait."),
    ).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    expect(
      await screen.findByText("Belum ada retur untuk penjualan ini."),
    ).toBeInTheDocument();
  });

  it("menampilkan pesan saat AUTH2", async () => {
    const { SaleServiceError } = await import("../services/saleService");
    mocks.saleGet.mockRejectedValue(
      new SaleServiceError(
        "Kasir hanya boleh melihat penjualan dalam 7 hari terakhir.",
        "AUTH2",
      ),
    );
    renderDetail();
    expect(
      await screen.findByText(
        "Kasir hanya boleh melihat penjualan dalam 7 hari terakhir.",
      ),
    ).toBeInTheDocument();
    const backLinks = screen.getAllByRole("link", {
      name: "Kembali ke Riwayat",
    });
    expect(backLinks.length).toBeGreaterThanOrEqual(1);
    for (const link of backLinks) {
      expect(link).toHaveAttribute("href", "/penjualan");
    }
  });
});
