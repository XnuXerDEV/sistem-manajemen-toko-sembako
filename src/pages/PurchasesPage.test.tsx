import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { PurchasesPage } from "./PurchasesPage";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  listPurchases: vi.fn(),
  listSuppliers: vi.fn(),
}));

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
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
  listPurchases: mocks.listPurchases,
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

const item = {
  purchaseId: "pur-1",
  docNumber: "PUR-202612-001",
  purchaseDate: "2026-12-10",
  supplierId: "sup-1",
  supplierName: "Supplier A",
  supplierIsTemporary: false,
  supplierInvoice: "INV-1",
  locationCode: "WAREHOUSE",
  locationName: "Gudang",
  locationId: "loc-wh",
  subtotal: "20000",
  discount: "0",
  total: "20000",
  paidTotal: "5000",
  remaining: "15000",
  paymentStatus: "PARTIAL",
  note: null,
  createdAt: "2026-12-10T01:00:00Z",
  createdBy: "admin-1",
  createdByName: "Admin",
  itemCount: 1,
};

const temporaryItem = {
  ...item,
  purchaseId: "pur-2",
  docNumber: "PUR-202612-002",
  supplierId: null,
  supplierName: "Toko Sumber",
  supplierIsTemporary: true,
};

function page() {
  return (
    <MemoryRouter>
      <PurchasesPage />
    </MemoryRouter>
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
  mocks.listSuppliers.mockResolvedValue({
    items: [{ id: "sup-1", name: "Supplier A", contact_person: null, phone: null, address: null, notes: null, is_active: true }],
    total: 1,
    limit: 200,
    offset: 0,
  });
  mocks.listPurchases.mockResolvedValue({
    items: [item, temporaryItem],
    total: 2,
    counts: { all: 2, unpaid: 0, partial: 1, paid: 1 },
    limit: 50,
    offset: 0,
  });
});

describe("PurchasesPage", () => {
  it("ADMIN melihat baris, counts, lencana Sementara, dan tombol Catat Pembelian", async () => {
    render(page());

    expect(await screen.findAllByText("PUR-202612-001")).not.toHaveLength(0);
    expect(screen.getByText(/Sebagian \(1\)/)).toBeInTheDocument();
    expect(screen.getAllByText("Sementara").length).toBeGreaterThan(0);
    expect(screen.getByRole("link", { name: /Catat Pembelian/i })).toHaveAttribute(
      "href",
      "/pembelian/baru",
    );
    expect(screen.getAllByRole("link", { name: /Detail/i }).length).toBeGreaterThan(0);
    expect(screen.getAllByText(/10-12-2026/).length).toBeGreaterThan(0);
  });

  it("OWNER hanya baca: lencana Hanya baca tanpa tombol Catat", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
    render(page());

    expect(await screen.findAllByText("PUR-202612-001")).not.toHaveLength(0);
    expect(screen.getByText("Hanya baca")).toBeInTheDocument();
    expect(screen.queryByRole("link", { name: /Catat Pembelian/i })).not.toBeInTheDocument();
  });

  it("filter status meneruskan status pembayaran ke RPC", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findAllByText("PUR-202612-001");

    await user.click(screen.getByRole("button", { name: /Lunas \(1\)/ }));

    await waitFor(() =>
      expect(mocks.listPurchases).toHaveBeenLastCalledWith(
        expect.objectContaining({ paymentStatus: "PAID" }),
      ),
    );
  });

  it("keadaan kosong berbeda untuk ADMIN dan OWNER", async () => {
    mocks.listPurchases.mockResolvedValue({
      items: [],
      total: 0,
      counts: { all: 0, unpaid: 0, partial: 0, paid: 0 },
      limit: 50,
      offset: 0,
    });
    const { unmount } = render(page());
    expect(
      await screen.findByText(/Belum ada pembelian\. Catat pembelian pertama Anda\./i),
    ).toBeInTheDocument();

    mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
    unmount();
    render(page());
    expect((await screen.findAllByText(/^Belum ada pembelian\.?$/i)).length).toBeGreaterThan(0);
    expect(screen.queryByRole("link", { name: /Catat Pembelian/i })).not.toBeInTheDocument();
  });

  it("galat menampilkan pesan dengan tombol coba lagi", async () => {
    mocks.listPurchases.mockRejectedValue(new Error("jaringan"));
    render(page());

    expect(await screen.findByText(/Gagal memuat daftar pembelian/i)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /Muat Ulang Data/i })).toBeInTheDocument();
  });

  it("filter tanggal diketik DD-MM-YYYY dan diteruskan sebagai ISO ke RPC", async () => {
    render(page());
    await screen.findAllByText("PUR-202612-001");

    fireEvent.change(screen.getByLabelText("Dari tanggal"), {
      target: { value: "01-12-2026" },
    });

    await waitFor(() =>
      expect(mocks.listPurchases).toHaveBeenLastCalledWith(
        expect.objectContaining({ dateFrom: "2026-12-01" }),
      ),
    );
    expect(screen.getByLabelText("Dari tanggal")).toHaveValue("01-12-2026");
  });

  it("dari tanggal setelah sampai tanggal menampilkan galat inline", async () => {
    render(page());
    await screen.findAllByText("PUR-202612-001");

    fireEvent.change(screen.getByLabelText("Dari tanggal"), {
      target: { value: "20-12-2026" },
    });
    fireEvent.change(screen.getByLabelText("Sampai tanggal"), {
      target: { value: "10-12-2026" },
    });

    expect(
      await screen.findByText(/Tanggal selesai tidak boleh sebelum tanggal mulai\./i),
    ).toBeInTheDocument();
  });
});
