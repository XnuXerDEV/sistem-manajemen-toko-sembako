import { render, screen } from "@testing-library/react";
import { MemoryRouter, Outlet } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { AuthenticatedRoutes } from "./AuthenticatedRoutes";

const mocks = vi.hoisted(() => ({ useAuth: vi.fn() }));
vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../components/AppShell", () => ({
  AppShell: () => (
    <div>
      <Outlet />
    </div>
  ),
}));

const marker = (text: string) => () => <div>{text}</div>;
vi.mock("../pages/HomePage", () => ({ HomePage: marker("HALAMAN BERANDA") }));
vi.mock("../pages/KasirPage", () => ({ KasirPage: marker("HALAMAN KASIR") }));
vi.mock("../pages/AdminPage", () => ({ AdminPage: marker("HALAMAN ADMIN") }));
vi.mock("../pages/NotFoundPage", () => ({ NotFoundPage: marker("HALAMAN TIDAK DITEMUKAN") }));
vi.mock("../pages/ComingSoonPage", () => ({ ComingSoonPage: marker("HALAMAN SEGERA") }));
vi.mock("../pages/ProductsPage", () => ({ ProductsPage: marker("HALAMAN PRODUK") }));
vi.mock("../pages/ProductDetailPage", () => ({
  ProductDetailPage: marker("HALAMAN DETAIL PRODUK"),
}));
vi.mock("../pages/SuppliersPage", () => ({
  SuppliersPage: marker("HALAMAN SUPPLIER"),
  SupplierDetailPage: marker("HALAMAN DETAIL SUPPLIER"),
}));
vi.mock("../pages/CustomersPage", () => ({ CustomersPage: marker("HALAMAN PELANGGAN") }));
vi.mock("../pages/StockListPage", () => ({ StockListPage: marker("HALAMAN STOK") }));
vi.mock("../pages/StockDetailPage", () => ({
  StockDetailPage: marker("HALAMAN DETAIL STOK"),
}));
vi.mock("../pages/StockOpeningPage", () => ({
  StockOpeningPage: marker("HALAMAN STOK AWAL"),
}));
vi.mock("../pages/StockTransferPage", () => ({
  StockTransferPage: marker("HALAMAN PINDAH"),
}));
vi.mock("../pages/StockTransferHistoryPage", () => ({
  StockTransferHistoryPage: marker("HALAMAN RIWAYAT PINDAH"),
}));
vi.mock("../pages/StockTransferDetailPage", () => ({
  StockTransferDetailPage: marker("HALAMAN DETAIL PINDAH"),
}));
vi.mock("../pages/StockRequestsPage", () => ({
  StockRequestsPage: marker("HALAMAN PERMINTAAN"),
}));
vi.mock("../pages/StockCountsPage", () => ({ StockCountsPage: marker("HALAMAN OPNAme") }));
vi.mock("../pages/StockCountDetailPage", () => ({
  StockCountDetailPage: marker("HALAMAN DETAIL OPNAme"),
}));
vi.mock("../pages/StockWarningsPage", () => ({
  StockWarningsPage: marker("HALAMAN PERINGATAN"),
}));
vi.mock("../pages/PurchasesPage", () => ({ PurchasesPage: marker("HALAMAN PEMBELIAN") }));
vi.mock("../pages/PurchaseCreatePage", () => ({
  PurchaseCreatePage: marker("HALAMAN CATAT PEMBELIAN"),
}));
vi.mock("../pages/PurchaseDetailPage", () => ({
  PurchaseDetailPage: marker("HALAMAN DETAIL PEMBELIAN"),
}));
vi.mock("../pages/SupplierPayablesPage", () => ({
  SupplierPayablesPage: marker("HALAMAN UTANG SUPPLIER"),
}));
vi.mock("../pages/SupplierPayableDetailPage", () => ({
  SupplierPayableDetailPage: marker("HALAMAN DETAIL UTANG SUPPLIER"),
}));

function renderAt(path: string) {
  return render(
    <MemoryRouter initialEntries={[path]}>
      <AuthenticatedRoutes />
    </MemoryRouter>,
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.useAuth.mockReturnValue({ status: "authenticated", user: { role: "CASHIER" } });
});

describe("rute pembelian per peran", () => {
  it("kasir ditolak di daftar, buat, dan detail pembelian", async () => {
    const first = renderAt("/pembelian");
    expect(
      await screen.findByText(/Anda tidak memiliki akses ke data ini\./i),
    ).toBeInTheDocument();
    expect(screen.queryByText("HALAMAN PEMBELIAN")).not.toBeInTheDocument();
    first.unmount();

    const second = renderAt("/pembelian/baru");
    expect(
      await screen.findByText(/Anda tidak memiliki akses ke data ini\./i),
    ).toBeInTheDocument();
    expect(screen.queryByText("HALAMAN CATAT PEMBELIAN")).not.toBeInTheDocument();
    second.unmount();

    renderAt("/pembelian/pur-1");
    expect(
      await screen.findByText(/Anda tidak memiliki akses ke data ini\./i),
    ).toBeInTheDocument();
    expect(screen.queryByText("HALAMAN DETAIL PEMBELIAN")).not.toBeInTheDocument();
  });

  it("owner ditolak di /pembelian/baru tetapi boleh daftar dan detail", async () => {
    mocks.useAuth.mockReturnValue({ status: "authenticated", user: { role: "OWNER" } });
    const first = renderAt("/pembelian/baru");
    expect(
      await screen.findByText(/Anda tidak memiliki akses ke data ini\./i),
    ).toBeInTheDocument();
    first.unmount();

    const second = renderAt("/pembelian");
    expect(await screen.findByText("HALAMAN PEMBELIAN")).toBeInTheDocument();
    second.unmount();

    renderAt("/pembelian/pur-1");
    expect(await screen.findByText("HALAMAN DETAIL PEMBELIAN")).toBeInTheDocument();
  });

  it("kasir ditolak di semua rute utang supplier", async () => {
    const first = renderAt("/pembelian/utang");
    expect(
      await screen.findByText(/Anda tidak memiliki akses ke data ini\./i),
    ).toBeInTheDocument();
    expect(screen.queryByText("HALAMAN UTANG SUPPLIER")).not.toBeInTheDocument();
    first.unmount();

    renderAt("/pembelian/utang/sup-1");
    expect(
      await screen.findByText(/Anda tidak memiliki akses ke data ini\./i),
    ).toBeInTheDocument();
    expect(screen.queryByText("HALAMAN DETAIL UTANG SUPPLIER")).not.toBeInTheDocument();
  });

  it("owner boleh daftar dan detail utang supplier", async () => {
    mocks.useAuth.mockReturnValue({ status: "authenticated", user: { role: "OWNER" } });
    const first = renderAt("/pembelian/utang");
    expect(await screen.findByText("HALAMAN UTANG SUPPLIER")).toBeInTheDocument();
    first.unmount();

    renderAt("/pembelian/utang/sup-1");
    expect(await screen.findByText("HALAMAN DETAIL UTANG SUPPLIER")).toBeInTheDocument();
  });

  it("admin boleh ketiga rute pembelian", async () => {
    mocks.useAuth.mockReturnValue({ status: "authenticated", user: { role: "ADMIN" } });
    const first = renderAt("/pembelian/baru");
    expect(await screen.findByText("HALAMAN CATAT PEMBELIAN")).toBeInTheDocument();
    first.unmount();

    renderAt("/pembelian");
    expect(await screen.findByText("HALAMAN PEMBELIAN")).toBeInTheDocument();
  });
});
