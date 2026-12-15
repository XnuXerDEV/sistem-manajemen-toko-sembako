import { render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { SupplierPayablesPage } from "./SupplierPayablesPage";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  listSupplierPayableSummary: vi.fn(),
}));

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/purchaseService", () => ({
  PurchaseServiceError: class PurchaseServiceError extends Error {
    code?: string;
    constructor(message: string, code?: string) {
      super(message);
      this.name = "PurchaseServiceError";
      this.code = code;
    }
  },
  listSupplierPayableSummary: mocks.listSupplierPayableSummary,
}));

const item = {
  supplierId: "sup-1",
  supplierName: "Supplier A",
  openPurchaseCount: 2,
  purchaseCount: 4,
  totalPurchaseAmount: "54000",
  totalPaid: "44000",
  totalOutstanding: "10000",
  oldestOpenDate: "2026-12-10",
};

function page() {
  return (
    <MemoryRouter>
      <SupplierPayablesPage />
    </MemoryRouter>
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
  mocks.listSupplierPayableSummary.mockResolvedValue({
    items: [item],
    total: 1,
    totals: { totalOutstanding: "10000", openPurchaseCount: 2 },
    limit: 50,
    offset: 0,
  });
});

describe("SupplierPayablesPage", () => {
  it("ADMIN melihat kartu total, baris, dan tombol Bayar Utang", async () => {
    render(page());

    expect(await screen.findByText(/Total utang ke supplier/)).toBeInTheDocument();
    expect(screen.getAllByText(/10\.000/).length).toBeGreaterThan(0);
    expect(screen.getAllByText("Supplier A").length).toBeGreaterThan(0);
    expect(screen.getAllByRole("link", { name: /Bayar Utang/i })[0]).toHaveAttribute(
      "href",
      "/pembelian/utang/sup-1",
    );
    expect(mocks.listSupplierPayableSummary).toHaveBeenCalledWith(
      expect.objectContaining({ status: "OPEN" }),
    );
  });

  it("OWNER hanya baca tanpa tombol bayar", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
    render(page());

    expect(await screen.findAllByText("Supplier A")).not.toHaveLength(0);
    expect(screen.getByText("Hanya baca")).toBeInTheDocument();
    expect(screen.queryByRole("link", { name: /Bayar Utang/i })).not.toBeInTheDocument();
  });

  it("OPEN kosong menampilkan pesan semua lunas", async () => {
    mocks.listSupplierPayableSummary.mockResolvedValue({
      items: [],
      total: 0,
      totals: { totalOutstanding: "0", openPurchaseCount: 0 },
      limit: 50,
      offset: 0,
    });
    render(page());

    expect(
      await screen.findByText(/Tidak ada utang supplier\. Semua pembelian sudah lunas\./i),
    ).toBeInTheDocument();
  });

  it("galat menampilkan pesan dengan tombol coba lagi", async () => {
    const user = userEvent.setup();
    mocks.listSupplierPayableSummary.mockRejectedValueOnce(new Error("jaringan"));
    render(page());

    expect(await screen.findByText(/Gagal memuat ringkasan utang supplier/i)).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: /Muat Ulang Data/i }));
    expect(await screen.findAllByText("Supplier A")).not.toHaveLength(0);
  });

  it("filter Semua meneruskan status ALL ke RPC", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findAllByText("Supplier A");

    await user.selectOptions(screen.getByLabelText("Tampilkan"), "ALL");

    expect(mocks.listSupplierPayableSummary).toHaveBeenLastCalledWith(
      expect.objectContaining({ status: "ALL" }),
    );
  });
});
