import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { StockWarningsPage } from "./StockWarningsPage";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  listStockSummary: vi.fn(),
  listStockBatches: vi.fn(),
}));

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/stockService", () => ({
  StockServiceError: class StockServiceError extends Error {
    code?: string;
    constructor(message: string, code?: string) {
      super(message);
      this.name = "StockServiceError";
      this.code = code;
    }
  },
  listStockSummary: mocks.listStockSummary,
  listStockBatches: mocks.listStockBatches,
}));

const item = {
  productId: "product-1",
  sku: "SKU-001",
  name: "Beras Pulen",
  baseUnitId: "unit-1",
  baseUnitCode: "kg",
  baseUnitName: "Kilogram",
  minStock: "5",
  warehouseQty: "2",
  storeQty: "1",
  totalQty: "3",
  inventoryValue: "30000",
  isLow: true,
  isOut: false,
  hasExpiring: true,
  nearestExpiry: "2026-12-20",
  status: "LOW",
};

function page() {
  return (
    <MemoryRouter>
      <StockWarningsPage />
    </MemoryRouter>
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.useAuth.mockReturnValue({ user: { role: "CASHIER" } });
  mocks.listStockSummary.mockResolvedValue({
    items: [item],
    total: 4,
    counts: { all: 20, low: 4, expiring: 7, out: 9 },
    limit: 50,
    offset: 0,
  });
});

describe("StockWarningsPage", () => {
  it("kasir melihat kartu hitungan dan daftar tanpa nilai/tautan detail, tanpa memanggil RPC khusus OWNER/ADMIN", async () => {
    const { container } = render(page());

    expect(await screen.findByRole("heading", { name: "Peringatan Keadaan Stok" })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /Stok menipis/ })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /Segera kedaluwarsa/ })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /Stok habis/ })).toBeInTheDocument();
    expect(screen.getAllByText("Beras Pulen").length).toBeGreaterThan(0);
    expect(screen.getAllByText(/20-12-2026/).length).toBeGreaterThan(0);

    expect(container.textContent).not.toMatch(/Rp|HPP/);
    expect(screen.queryByRole("link", { name: /Detail/i })).not.toBeInTheDocument();
    expect(mocks.listStockBatches).not.toHaveBeenCalled();
  });

  it("kartu yang diklik mengubah filter RPC", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findAllByText("Beras Pulen");

    await user.click(screen.getByRole("button", { name: /Segera kedaluwarsa/ }));

    await waitFor(() =>
      expect(mocks.listStockSummary).toHaveBeenCalledWith(
        expect.objectContaining({ filter: "EXPIRING" }),
      ),
    );
  });

  it("ADMIN melihat tautan Detail per produk", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
    render(page());
    await screen.findAllByText("Beras Pulen");

    expect(screen.getAllByRole("link", { name: /Detail/i }).length).toBeGreaterThan(0);
    expect(screen.getAllByRole("link", { name: /Detail/i })[0]).toHaveAttribute(
      "href",
      "/stok/product-1",
    );
  });
});
