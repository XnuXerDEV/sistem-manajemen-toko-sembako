import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { PurchaseReturnListPage } from "./PurchaseReturnListPage";
import type { PurchaseReturnListPage as PurchaseReturnListPageData } from "../services/purchaseReturnService";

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
    purchaseReturnList: vi.fn(),
  };
});

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/purchaseReturnService", () => ({
  PurchaseReturnServiceError: mocks.PurchaseReturnServiceError,
  purchaseReturnList: mocks.purchaseReturnList,
}));

const LIST: PurchaseReturnListPageData = {
  items: [
    {
      returnId: "ret-1",
      returnNumber: "PRT-202612-002",
      purchaseId: "pur-1",
      docNumber: "PUR-202612-003",
      returnedAt: "2026-12-22T08:00:00Z",
      returnedBy: "Admin Toko",
      reason: "Barang rusak",
      totalValue: "590000",
      payableReduction: "400000",
      refundReceived: "190000",
    },
  ],
  total: 1,
  limit: 20,
  offset: 0,
};

function page() {
  return (
    <MemoryRouter initialEntries={["/pembelian/retur"]}>
      <Routes>
        <Route path="/pembelian/retur" element={<PurchaseReturnListPage />} />
      </Routes>
    </MemoryRouter>
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
  mocks.purchaseReturnList.mockResolvedValue(LIST);
});

describe("PurchaseReturnListPage", () => {
  it("OWNER dapat membaca daftar retur dan tautan detail", async () => {
    render(page());

    expect(
      await screen.findByRole("heading", { name: "Retur ke Supplier" }),
    ).toBeInTheDocument();
    expect(mocks.purchaseReturnList).toHaveBeenCalledWith({
      dateFrom: null,
      dateTo: null,
      limit: 20,
      offset: 0,
    });
    expect(screen.getAllByText("PRT-202612-002").length).toBeGreaterThan(0);
    expect(screen.getAllByText("PUR-202612-003").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Rp590.000").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Rp400.000").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Rp190.000").length).toBeGreaterThan(0);
    const links = screen.getAllByRole("link", { name: /Detail/i });
    expect(links.length).toBeGreaterThan(0);
    for (const link of links) {
      expect(link).toHaveAttribute("href", "/pembelian/retur/ret-1");
    }
  });

  it("ADMIN dapat membaca daftar retur", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
    render(page());

    expect(
      await screen.findByRole("heading", { name: "Retur ke Supplier" }),
    ).toBeInTheDocument();
    expect(screen.getAllByText("PRT-202612-002").length).toBeGreaterThan(0);
    expect(mocks.purchaseReturnList).toHaveBeenCalledTimes(1);
  });

  it("kasir ditolak tanpa memanggil layanan", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "CASHIER" } });
    render(page());

    expect(
      await screen.findByText("Anda tidak memiliki akses ke data ini."),
    ).toBeInTheDocument();
    expect(
      screen.getByText("Hanya Owner atau Admin yang dapat melihat retur supplier."),
    ).toBeInTheDocument();
    expect(mocks.purchaseReturnList).not.toHaveBeenCalled();
  });

  it("AUTH2 dari server ditampilkan sebagai penolakan akses yang ramah", async () => {
    mocks.purchaseReturnList.mockRejectedValue(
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
    expect(
      screen.queryByText(/mengubah persediaan/),
    ).not.toBeInTheDocument();
  });

  it("galat server menampilkan kode + pesan apa adanya dan bisa dicoba lagi", async () => {
    const user = userEvent.setup();
    mocks.purchaseReturnList
      .mockRejectedValueOnce(
        new mocks.PurchaseReturnServiceError(
          "PRT01: Gagal membaca daftar retur.",
          "PRT01",
          undefined,
          "business",
        ),
      )
      .mockResolvedValueOnce(LIST);
    render(page());

    expect(
      await screen.findByText("PRT01: Gagal membaca daftar retur."),
    ).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Coba lagi" }));
    await waitFor(() =>
      expect(mocks.purchaseReturnList).toHaveBeenCalledTimes(2),
    );
    expect(
      await screen.findByText("Retur ke Supplier"),
    ).toBeInTheDocument();
    await waitFor(() =>
      expect(screen.getAllByText("PRT-202612-002").length).toBeGreaterThan(0),
    );
  });
});
