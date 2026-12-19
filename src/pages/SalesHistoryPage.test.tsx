import { fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { SaleDetailPage } from "./SaleDetailPage";
import { SalesHistoryPage } from "./SalesHistoryPage";
import type { SaleDetail, SaleListPage } from "../services/saleService";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  saleList: vi.fn(),
  saleGet: vi.fn(),
  listCustomers: vi.fn(),
  listCashierProfiles: vi.fn(),
}));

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
vi.mock("../services/customerService", () => ({
  listCustomers: mocks.listCustomers,
}));
vi.mock("../services/profileService", () => ({
  listCashierProfiles: mocks.listCashierProfiles,
}));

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
  status: "COMPLETED",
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
    limit: 10,
    offset: 0,
    ...overrides,
  };
}

const CASHIER_DETAIL: SaleDetail = {
  saleId: "sale-1",
  saleNumber: "SAL-202612-014",
  soldAt: "2026-12-16T02:22:00Z",
  status: "COMPLETED",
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

function setRole(role: "OWNER" | "ADMIN" | "CASHIER") {
  mocks.useAuth.mockReturnValue({
    status: "authenticated",
    user: {
      id: "u-1",
      email: "u@example.test",
      fullName: "Pengguna",
      role,
    },
  });
}

function renderHistory() {
  return render(
    <MemoryRouter initialEntries={["/penjualan"]}>
      <Routes>
        <Route path="/penjualan" element={<SalesHistoryPage />} />
        <Route path="/kasir" element={<div>HALAMAN KASIR</div>} />
      </Routes>
    </MemoryRouter>,
  );
}

function renderDetail(saleId = "sale-1") {
  return render(
    <MemoryRouter initialEntries={[`/penjualan/${saleId}`]}>
      <Routes>
        <Route path="/penjualan/:saleId" element={<SaleDetailPage />} />
        <Route path="/penjualan" element={<div>HALAMAN RIWAYAT</div>} />
      </Routes>
    </MemoryRouter>,
  );
}

beforeEach(() => {
  vi.resetAllMocks();
  mocks.useAuth.mockReturnValue({
    status: "authenticated",
    user: {
      id: "u-1",
      email: "u@example.test",
      fullName: "Pengguna",
      role: "CASHIER",
    },
  });
  mocks.saleList.mockResolvedValue(page());
  mocks.saleGet.mockResolvedValue(CASHIER_DETAIL);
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
  it("menampilkan kartu transaksi pribadi 7 hari dengan lencana kredit dan paginasi", async () => {
    mocks.saleList.mockResolvedValue(
      page({
        items: [
          {
            ...ITEM_BASE,
            customerId: "c-1",
            customerName: "Ibu Sari",
            creditAmount: "5000",
            receivableRemaining: "5000",
          },
        ],
        total: 12,
      }),
    );
    renderHistory();

    expect(
      await screen.findByRole("heading", { name: "Riwayat Penjualan" }),
    ).toBeInTheDocument();
    expect(
      screen.getByText("Transaksi Anda dalam 7 hari terakhir"),
    ).toBeInTheDocument();
    expect(mocks.saleList).toHaveBeenCalledWith({ limit: 10, offset: 0 });
    expect(screen.getByText("SAL-202612-014")).toBeInTheDocument();
    expect(screen.getByText(/16-12-2026, 09:22 WIB/)).toBeInTheDocument();
    expect(screen.getByText("Rp12.500")).toBeInTheDocument();
    expect(screen.getByText("Kredit", { selector: "span" })).toBeInTheDocument();
    expect(screen.getAllByText("Piutang").length).toBeGreaterThanOrEqual(2);
    expect(screen.getAllByText("Rp5.000").length).toBeGreaterThanOrEqual(1);
    expect(screen.getByRole("link", { name: /Detail/ })).toHaveAttribute(
      "href",
      "/penjualan/sale-1",
    );
    expect(screen.getByRole("link", { name: "Penjualan" })).toHaveAttribute(
      "href",
      "/kasir",
    );
    expect(screen.getByText("Belum tersedia")).toBeInTheDocument();

    expect(screen.getByRole("button", { name: /Sebelumnya/ })).toBeDisabled();
    fireEvent.click(screen.getByRole("button", { name: /Berikutnya/ }));
    await waitFor(() =>
      expect(mocks.saleList).toHaveBeenLastCalledWith({ limit: 10, offset: 10 }),
    );
    expect(screen.getByRole("button", { name: /Sebelumnya/ })).not.toBeDisabled();
  });

  it("menampilkan keadaan kosong", async () => {
    mocks.saleList.mockResolvedValue(page({ items: [], total: 0 }));
    renderHistory();
    expect(
      await screen.findByText("Belum ada transaksi dalam 7 hari terakhir."),
    ).toBeInTheDocument();
  });

  it("menampilkan galat dan dapat mencoba lagi", async () => {
    const { SaleServiceError } = await import("../services/saleService");
    mocks.saleList
      .mockRejectedValueOnce(new SaleServiceError("Jaringan putus."))
      .mockResolvedValueOnce(page());
    renderHistory();
    expect(await screen.findByText("Jaringan putus.")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Muat Ulang Data" }));
    expect(await screen.findByText("SAL-202612-014")).toBeInTheDocument();
  });

  it("menampilkan pesan ramah saat AUTH2", async () => {
    const { SaleServiceError } = await import("../services/saleService");
    mocks.saleList.mockRejectedValue(
      new SaleServiceError("Kasir hanya boleh melihat miliknya.", "AUTH2"),
    );
    renderHistory();
    expect(
      await screen.findByText("Kasir hanya boleh melihat miliknya."),
    ).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "Ke Halaman Kasir" }),
    ).toHaveAttribute("href", "/kasir");
  });
});

describe("SalesHistoryPage admin", () => {
  it("menampilkan tabel dengan filter tanggal, kasir, pelanggan, dan total keseluruhan", async () => {
    setRole("OWNER");
    mocks.saleList.mockResolvedValue(
      page({
        items: [
          {
            ...ITEM_BASE,
            creditAmount: "5000",
            grossProfit: "3500",
            cashierUserName: "Siti Rahma",
          },
          {
            ...ITEM_BASE,
            saleId: "sale-2",
            saleNumber: "SAL-202612-015",
            grossProfit: "1000",
            customerName: "Ibu Sari",
          },
        ],
        total: 25,
      }),
    );
    renderHistory();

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
    ]) {
      expect(
        within(table).getByRole("columnheader", { name: heading }),
      ).toBeInTheDocument();
    }
    expect(within(table).getAllByText("—")).toHaveLength(6);
    expect(within(table).getByText("Rp3.500")).toBeInTheDocument();
    expect(within(table).getByText("Rp5.000")).toBeInTheDocument();
    expect(within(table).getByText("SAL-202612-015")).toBeInTheDocument();
    expect(
      within(table)
        .getByRole("link", { name: "SAL-202612-014" })
        .getAttribute("href"),
    ).toBe("/penjualan/sale-1");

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
      expect(mocks.saleList).toHaveBeenLastCalledWith(
        expect.objectContaining({
          from: null,
          to: null,
          customerId: null,
          cashierUserId: null,
        }),
      ),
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
    fireEvent.click(screen.getByRole("button", { name: "Muat Ulang Data" }));
    expect(await screen.findByRole("table")).toBeInTheDocument();
  });
});

describe("SaleDetailPage", () => {
  it("kasir melihat detail tanpa data modal, laba, atau alokasi batch", async () => {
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

    const text = document.body.textContent ?? "";
    expect(text).not.toMatch(/cogs/i);
    expect(text).not.toMatch(/profit/i);
    expect(text).not.toMatch(/allocations/i);
    expect(text).not.toMatch(/Modal Aktual/);
    expect(text).not.toMatch(/Laba Kotor/);
    expect(text).not.toMatch(/Alokasi Batch/);
    expect(text).not.toMatch(/Batalkan|Retur/i);
    expect(
      screen.getByRole("link", { name: "Kembali ke Riwayat" }),
    ).toHaveAttribute("href", "/penjualan");
  });

  it("owner/admin melihat modal aktual, laba kotor, dan alokasi batch", async () => {
    setRole("OWNER");
    mocks.saleGet.mockResolvedValue(MANAGER_DETAIL);
    renderDetail();

    expect(
      await screen.findByRole("heading", { name: "Detail Penjualan" }),
    ).toBeInTheDocument();
    expect(screen.getByText("Modal Aktual (HPP FIFO)")).toBeInTheDocument();
    expect(screen.getByText("Rp13.950")).toBeInTheDocument();
    expect(screen.getByText("Total Laba Kotor")).toBeInTheDocument();
    expect(screen.getAllByText("Rp3.000").length).toBeGreaterThanOrEqual(2);
    expect(screen.getByText("Alokasi Batch")).toBeInTheDocument();
    expect(screen.getByText("B-0194")).toBeInTheDocument();
    expect(screen.getByText(/1,5 @ Rp9\.300/)).toBeInTheDocument();
    expect(screen.getByText("Diskon disetujui")).toBeInTheDocument();
    expect(screen.getAllByText("Di bawah modal").length).toBeGreaterThanOrEqual(1);
    expect(screen.getAllByText("Transfer").length).toBeGreaterThanOrEqual(2);
    expect(screen.getAllByText("Kredit").length).toBeGreaterThanOrEqual(2);
    expect(screen.queryByRole("button", { name: /Batalkan|Retur/i })).not.toBeInTheDocument();
  });

  it("menampilkan galat dan dapat mencoba lagi", async () => {
    const { SaleServiceError } = await import("../services/saleService");
    mocks.saleGet
      .mockRejectedValueOnce(new SaleServiceError("Gagal memuat detail."))
      .mockResolvedValueOnce(CASHIER_DETAIL);
    renderDetail();
    expect(await screen.findByText("Gagal memuat detail.")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Muat Ulang Data" }));
    expect(await screen.findByText("Beras Pandan Wangi")).toBeInTheDocument();
  });

  it("menampilkan pesan saat AUTH2", async () => {
    const { SaleServiceError } = await import("../services/saleService");
    mocks.saleGet.mockRejectedValue(
      new SaleServiceError("Kasir hanya boleh melihat miliknya.", "AUTH2"),
    );
    renderDetail();
    expect(
      await screen.findByText("Kasir hanya boleh melihat miliknya."),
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
