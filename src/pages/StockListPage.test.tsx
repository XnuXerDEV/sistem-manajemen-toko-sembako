import { render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { StockListPage } from "./StockListPage";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  listStockSummary: vi.fn(),
  listStockTransferRequests: vi.fn(),
}));

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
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
}));

const item = {
  productId: "product-1",
  sku: "SKU-001",
  name: "Beras Pulen",
  baseUnitId: "unit-1",
  baseUnitCode: "kg",
  baseUnitName: "Kilogram",
  minStock: "5",
  warehouseQty: "12.5",
  storeQty: "3",
  totalQty: "15.5",
  inventoryValue: "213000",
  isLow: false,
  isOut: false,
  hasExpiring: true,
  nearestExpiry: "2026-12-20",
  status: "EXPIRING",
};

function page() {
  return (
    <MemoryRouter>
      <StockListPage />
    </MemoryRouter>
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
  mocks.listStockSummary.mockResolvedValue({
    items: [item],
    total: 1,
    counts: { all: 1, low: 0, expiring: 1, out: 0 },
    limit: 50,
    offset: 0,
  });
  mocks.listStockTransferRequests.mockResolvedValue({
    items: [],
    total: 2,
    counts: { all: 2, pending: 2, approved: 0, rejected: 0 },
    limit: 1,
    offset: 0,
  });
});

describe("StockListPage", () => {
  it("ADMIN melihat nilai, tombol Catat Stok Awal, dan tautan detail", async () => {
    render(page());

    expect(await screen.findAllByText("Beras Pulen")).not.toHaveLength(0);
    expect(screen.getAllByText(/213\.000|Rp213|213000/).length).toBeGreaterThan(0);
    expect(screen.getByRole("link", { name: /Catat Stok Awal/i })).toHaveAttribute(
      "href",
      "/stok/awal",
    );
    expect(screen.getAllByRole("link", { name: /Detail/i }).length).toBeGreaterThan(0);
    expect(screen.getAllByText("Segera kedaluwarsa").length).toBeGreaterThan(0);
    expect(await screen.findByRole("link", { name: /Permintaan Masuk \(2\)/i })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: /Pindahkan Stok/i })).toHaveAttribute("href", "/stok/pindah");
    expect(screen.getByRole("link", { name: /Stok Opname/i })).toHaveAttribute("href", "/stok/opname");
    expect(screen.getByRole("link", { name: /^Peringatan$/i })).toHaveAttribute("href", "/stok/peringatan");
  });

  it("OWNER melihat nilai dan detail tanpa tombol Catat Stok Awal", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
    render(page());

    expect(await screen.findAllByText("Beras Pulen")).not.toHaveLength(0);
    expect(screen.queryByRole("link", { name: /Catat Stok Awal/i })).not.toBeInTheDocument();
    expect(screen.getAllByRole("link", { name: /Detail/i }).length).toBeGreaterThan(0);
    expect(screen.getByRole("link", { name: /Riwayat/i })).toHaveAttribute("href", "/stok/pindah/riwayat");
    expect(screen.getByRole("link", { name: /^Permintaan$/i })).toHaveAttribute("href", "/stok/permintaan");
    expect(screen.getByRole("link", { name: /Stok Opname/i })).toHaveAttribute("href", "/stok/opname");
    expect(screen.getByRole("link", { name: /^Peringatan$/i })).toHaveAttribute("href", "/stok/peringatan");
  });

  it("CASHIER hanya melihat jumlah stok tanpa nilai, HPP, detail, atau tombol awal", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "CASHIER" } });
    mocks.listStockSummary.mockResolvedValue({
      items: [{ ...item, inventoryValue: null }],
      total: 1,
      counts: { all: 1, low: 0, expiring: 1, out: 0 },
      limit: 50,
      offset: 0,
    });
    const { container } = render(page());

    expect(await screen.findAllByText("Beras Pulen")).not.toHaveLength(0);
    expect(container.textContent).not.toMatch(/Rp|213/);
    expect(container.textContent).not.toMatch(/HPP|Nilai persediaan/i);
    expect(screen.queryByRole("link", { name: /Catat Stok Awal/i })).not.toBeInTheDocument();
    expect(screen.queryByRole("link", { name: /Detail/i })).not.toBeInTheDocument();
    expect(screen.queryByRole("link", { name: /Pindahkan|Opname/i })).not.toBeInTheDocument();
    expect(screen.getByRole("link", { name: /Ajukan Permintaan/i })).toHaveAttribute("href", "/stok/permintaan");
    expect(screen.getByRole("link", { name: /^Peringatan$/i })).toHaveAttribute("href", "/stok/peringatan");
    expect(screen.queryByRole("link", { name: /Stok Opname/i })).not.toBeInTheDocument();
    expect(container.querySelector('a[href="/stok/awal"]')).toBeNull();
    expect(container.querySelector('a[href^="/stok/product-1"]')).toBeNull();
  });

  it("filter menipis meneruskan filter LOW ke RPC", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findAllByText("Beras Pulen");

    await user.selectOptions(screen.getByLabelText("Filter stok"), "LOW");

    expect(mocks.listStockSummary).toHaveBeenLastCalledWith(
      expect.objectContaining({ filter: "LOW" }),
    );
  });

  it("menampilkan galat dengan tombol Coba lagi", async () => {
    mocks.listStockSummary.mockRejectedValue(new Error("jaringan"));
    render(page());

    expect(await screen.findByText(/Gagal memuat daftar stok/i)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /Muat Ulang Data/i })).toBeInTheDocument();
  });
});
