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
vi.mock("../pages/KasPage", () => ({ KasPage: marker("HALAMAN KAS") }));
vi.mock("../pages/ReceivablesPage", () => ({
  ReceivablesPage: marker("HALAMAN PIUTANG"),
}));
vi.mock("../pages/ReceivableDetailPage", () => ({
  ReceivableDetailPage: marker("HALAMAN DETAIL PIUTANG"),
}));
vi.mock("../pages/AturPinPage", () => ({ AturPinPage: marker("HALAMAN ATUR PIN") }));
vi.mock("../pages/ResetPinPage", () => ({ ResetPinPage: marker("HALAMAN RESET PIN") }));
vi.mock("../pages/SalesHistoryPage", () => ({
  SalesHistoryPage: marker("HALAMAN RIWAYAT PENJUALAN"),
}));
vi.mock("../pages/SaleDetailPage", () => ({
  SaleDetailPage: marker("HALAMAN DETAIL PENJUALAN"),
}));
vi.mock("../pages/SaleReturnPage", () => ({
  SaleReturnPage: marker("HALAMAN RETUR PENJUALAN"),
}));
vi.mock("../pages/SaleVoidPage", () => ({
  SaleVoidPage: marker("HALAMAN BATALKAN PENJUALAN"),
}));
vi.mock("../pages/SaleReturnDetailPage", () => ({
  SaleReturnDetailPage: marker("HALAMAN DETAIL RETUR"),
}));
vi.mock("../pages/SaleVoidDetailPage", () => ({
  SaleVoidDetailPage: marker("HALAMAN DETAIL PEMBATALAN"),
}));
vi.mock("../pages/PurchaseReturnPage", () => ({
  PurchaseReturnPage: marker("HALAMAN BUAT RETUR SUPPLIER"),
}));
vi.mock("../pages/PurchaseReturnDetailPage", () => ({
  PurchaseReturnDetailPage: marker("HALAMAN DETAIL RETUR SUPPLIER"),
}));
vi.mock("../pages/PurchaseReturnListPage", () => ({
  PurchaseReturnListPage: marker("HALAMAN DAFTAR RETUR SUPPLIER"),
}));
vi.mock("../pages/LedgerPage", () => ({
  LedgerPage: marker("HALAMAN KEUANGAN"),
}));
vi.mock("../pages/JournalDetailPage", () => ({
  JournalDetailPage: marker("HALAMAN DETAIL JURNAL"),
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

describe("rute retur supplier per peran", () => {
  it("ADMIN boleh membuka buat retur, daftar, dan detail retur supplier", async () => {
    mocks.useAuth.mockReturnValue({ status: "authenticated", user: { role: "ADMIN" } });

    const create = renderAt("/pembelian/pur-1/retur");
    expect(
      await screen.findByText("HALAMAN BUAT RETUR SUPPLIER"),
    ).toBeInTheDocument();
    create.unmount();

    const list = renderAt("/pembelian/retur");
    expect(
      await screen.findByText("HALAMAN DAFTAR RETUR SUPPLIER"),
    ).toBeInTheDocument();
    list.unmount();

    renderAt("/pembelian/retur/ret-1");
    expect(
      await screen.findByText("HALAMAN DETAIL RETUR SUPPLIER"),
    ).toBeInTheDocument();
  });

  it("OWNER boleh membaca daftar dan detail, tetapi ditolak di rute buat retur", async () => {
    mocks.useAuth.mockReturnValue({ status: "authenticated", user: { role: "OWNER" } });

    const create = renderAt("/pembelian/pur-1/retur");
    expect(
      await screen.findByText(/Anda tidak memiliki akses ke data ini\./i),
    ).toBeInTheDocument();
    expect(
      screen.queryByText("HALAMAN BUAT RETUR SUPPLIER"),
    ).not.toBeInTheDocument();
    create.unmount();

    const list = renderAt("/pembelian/retur");
    expect(
      await screen.findByText("HALAMAN DAFTAR RETUR SUPPLIER"),
    ).toBeInTheDocument();
    list.unmount();

    renderAt("/pembelian/retur/ret-1");
    expect(
      await screen.findByText("HALAMAN DETAIL RETUR SUPPLIER"),
    ).toBeInTheDocument();
  });

  it("kasir ditolak di ketiga rute retur supplier", async () => {
    mocks.useAuth.mockReturnValue({ status: "authenticated", user: { role: "CASHIER" } });

    const create = renderAt("/pembelian/pur-1/retur");
    expect(
      await screen.findByText(/Anda tidak memiliki akses ke data ini\./i),
    ).toBeInTheDocument();
    expect(
      screen.queryByText("HALAMAN BUAT RETUR SUPPLIER"),
    ).not.toBeInTheDocument();
    create.unmount();

    const list = renderAt("/pembelian/retur");
    expect(
      await screen.findByText(/Anda tidak memiliki akses ke data ini\./i),
    ).toBeInTheDocument();
    expect(
      screen.queryByText("HALAMAN DAFTAR RETUR SUPPLIER"),
    ).not.toBeInTheDocument();
    list.unmount();

    renderAt("/pembelian/retur/ret-1");
    expect(
      await screen.findByText(/Anda tidak memiliki akses ke data ini\./i),
    ).toBeInTheDocument();
    expect(
      screen.queryByText("HALAMAN DETAIL RETUR SUPPLIER"),
    ).not.toBeInTheDocument();
  });
});

describe("rute keuangan per peran", () => {
  it("kasir ditolak di /keuangan dan /keuangan/jurnal/:entryId", async () => {
    mocks.useAuth.mockReturnValue({
      status: "authenticated",
      user: { role: "CASHIER" },
    });

    const list = renderAt("/keuangan");
    expect(
      await screen.findByText(/Anda tidak memiliki akses ke data ini\./i),
    ).toBeInTheDocument();
    expect(screen.queryByText("HALAMAN KEUANGAN")).not.toBeInTheDocument();
    list.unmount();

    renderAt("/keuangan/jurnal/ent-1");
    expect(
      await screen.findByText(/Anda tidak memiliki akses ke data ini\./i),
    ).toBeInTheDocument();
    expect(screen.queryByText("HALAMAN DETAIL JURNAL")).not.toBeInTheDocument();
  });

  it("OWNER dan ADMIN boleh membuka /keuangan dan detail jurnal", async () => {
    for (const role of ["OWNER", "ADMIN"] as const) {
      mocks.useAuth.mockReturnValue({ status: "authenticated", user: { role } });

      const list = renderAt("/keuangan?tab=jurnal");
      expect(await screen.findByText("HALAMAN KEUANGAN")).toBeInTheDocument();
      list.unmount();

      const detail = renderAt("/keuangan/jurnal/ent-1");
      expect(
        await screen.findByText("HALAMAN DETAIL JURNAL"),
      ).toBeInTheDocument();
      detail.unmount();
    }
  });
});

describe("rute kas, piutang, dan PIN per peran", () => {
  it("semua peran dapat membuka /kas, /piutang, detail piutang, dan /akun/pin", async () => {
    for (const role of ["OWNER", "ADMIN", "CASHIER"] as const) {
      mocks.useAuth.mockReturnValue({ status: "authenticated", user: { role } });

      const kas = renderAt("/kas");
      expect(await screen.findByText("HALAMAN KAS")).toBeInTheDocument();
      kas.unmount();

      const list = renderAt("/piutang");
      expect(await screen.findByText("HALAMAN PIUTANG")).toBeInTheDocument();
      list.unmount();

      const detail = renderAt("/piutang/c-1");
      expect(await screen.findByText("HALAMAN DETAIL PIUTANG")).toBeInTheDocument();
      detail.unmount();

      const pin = renderAt("/akun/pin");
      expect(await screen.findByText("HALAMAN ATUR PIN")).toBeInTheDocument();
      pin.unmount();
    }
  });

  it("hanya OWNER dan ADMIN yang boleh membuka /akun/reset-pin", async () => {
    mocks.useAuth.mockReturnValue({ status: "authenticated", user: { role: "CASHIER" } });
    const denied = renderAt("/akun/reset-pin");
    expect(
      await screen.findByText(/Anda tidak memiliki akses ke data ini\./i),
    ).toBeInTheDocument();
    expect(screen.queryByText("HALAMAN RESET PIN")).not.toBeInTheDocument();
    denied.unmount();

    for (const role of ["OWNER", "ADMIN"] as const) {
      mocks.useAuth.mockReturnValue({ status: "authenticated", user: { role } });
      const allowed = renderAt("/akun/reset-pin");
      expect(await screen.findByText("HALAMAN RESET PIN")).toBeInTheDocument();
      allowed.unmount();
    }
  });
});

describe("rute kasir dan riwayat penjualan per peran", () => {
  it("semua peran dapat membuka /kasir, /penjualan, dan detail penjualan", async () => {
    for (const role of ["OWNER", "ADMIN", "CASHIER"] as const) {
      mocks.useAuth.mockReturnValue({ status: "authenticated", user: { role } });

      const kasir = renderAt("/kasir");
      expect(await screen.findByText("HALAMAN KASIR")).toBeInTheDocument();
      kasir.unmount();

      const history = renderAt("/penjualan");
      expect(
        await screen.findByText("HALAMAN RIWAYAT PENJUALAN"),
      ).toBeInTheDocument();
      history.unmount();

      const detail = renderAt("/penjualan/sale-1");
      expect(
        await screen.findByText("HALAMAN DETAIL PENJUALAN"),
      ).toBeInTheDocument();
      detail.unmount();
    }
  });

  it("semua peran dapat membuka retur, pembatalan, dan detailnya", async () => {
    for (const role of ["OWNER", "ADMIN", "CASHIER"] as const) {
      mocks.useAuth.mockReturnValue({ status: "authenticated", user: { role } });

      const retur = renderAt("/penjualan/sale-1/retur");
      expect(
        await screen.findByText("HALAMAN RETUR PENJUALAN"),
      ).toBeInTheDocument();
      retur.unmount();

      const batal = renderAt("/penjualan/sale-1/batal");
      expect(
        await screen.findByText("HALAMAN BATALKAN PENJUALAN"),
      ).toBeInTheDocument();
      batal.unmount();

      const returDetail = renderAt("/penjualan/retur/ret-1");
      expect(
        await screen.findByText("HALAMAN DETAIL RETUR"),
      ).toBeInTheDocument();
      returDetail.unmount();

      const voidDetail = renderAt("/penjualan/dibatalkan/void-1");
      expect(
        await screen.findByText("HALAMAN DETAIL PEMBATALAN"),
      ).toBeInTheDocument();
      voidDetail.unmount();
    }
  });
});