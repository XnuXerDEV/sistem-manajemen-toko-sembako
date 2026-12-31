import { lazy, Suspense } from "react";
import { Route, Routes } from "react-router-dom";
import { ALL_ROLES } from "../auth/types";
import { CashierSessionProvider } from "../components/CashierSessionContext";
import { LoadingScreen } from "../components/LoadingScreen";
import { getMenuItem } from "../navigation/menu";

const AppShell = lazy(async () => ({
  default: (await import("../components/AppShell")).AppShell,
}));
const RoleRoute = lazy(async () => ({
  default: (await import("../components/RoleRoute")).RoleRoute,
}));
const HomePage = lazy(async () => ({
  default: (await import("../pages/HomePage")).HomePage,
}));
const KasirPage = lazy(async () => ({
  default: (await import("../pages/KasirPage")).KasirPage,
}));
const AdminPage = lazy(async () => ({
  default: (await import("../pages/AdminPage")).AdminPage,
}));
const NotFoundPage = lazy(async () => ({
  default: (await import("../pages/NotFoundPage")).NotFoundPage,
}));
const ComingSoonPage = lazy(async () => ({
  default: (await import("../pages/ComingSoonPage")).ComingSoonPage,
}));
const ProductsPage = lazy(async () => ({
  default: (await import("../pages/ProductsPage")).ProductsPage,
}));
const ProductDetailPage = lazy(async () => ({
  default: (await import("../pages/ProductDetailPage")).ProductDetailPage,
}));
const SuppliersPage = lazy(async () => ({
  default: (await import("../pages/SuppliersPage")).SuppliersPage,
}));
const SupplierDetailPage = lazy(async () => ({
  default: (await import("../pages/SuppliersPage")).SupplierDetailPage,
}));
const CustomersPage = lazy(async () => ({
  default: (await import("../pages/CustomersPage")).CustomersPage,
}));
const StockListPage = lazy(async () => ({
  default: (await import("../pages/StockListPage")).StockListPage,
}));
const StockDetailPage = lazy(async () => ({
  default: (await import("../pages/StockDetailPage")).StockDetailPage,
}));
const StockOpeningPage = lazy(async () => ({
  default: (await import("../pages/StockOpeningPage")).StockOpeningPage,
}));
const StockTransferPage = lazy(async () => ({
  default: (await import("../pages/StockTransferPage")).StockTransferPage,
}));
const StockTransferHistoryPage = lazy(async () => ({
  default: (await import("../pages/StockTransferHistoryPage")).StockTransferHistoryPage,
}));
const StockTransferDetailPage = lazy(async () => ({
  default: (await import("../pages/StockTransferDetailPage")).StockTransferDetailPage,
}));
const StockRequestsPage = lazy(async () => ({
  default: (await import("../pages/StockRequestsPage")).StockRequestsPage,
}));
const StockCountsPage = lazy(async () => ({
  default: (await import("../pages/StockCountsPage")).StockCountsPage,
}));
const StockCountDetailPage = lazy(async () => ({
  default: (await import("../pages/StockCountDetailPage")).StockCountDetailPage,
}));
const StockWarningsPage = lazy(async () => ({
  default: (await import("../pages/StockWarningsPage")).StockWarningsPage,
}));
const PurchasesPage = lazy(async () => ({
  default: (await import("../pages/PurchasesPage")).PurchasesPage,
}));
const PurchaseCreatePage = lazy(async () => ({
  default: (await import("../pages/PurchaseCreatePage")).PurchaseCreatePage,
}));
const PurchaseDetailPage = lazy(async () => ({
  default: (await import("../pages/PurchaseDetailPage")).PurchaseDetailPage,
}));
const PurchaseReturnPage = lazy(async () => ({
  default: (await import("../pages/PurchaseReturnPage")).PurchaseReturnPage,
}));
const PurchaseReturnDetailPage = lazy(async () => ({
  default: (await import("../pages/PurchaseReturnDetailPage")).PurchaseReturnDetailPage,
}));
const PurchaseReturnListPage = lazy(async () => ({
  default: (await import("../pages/PurchaseReturnListPage")).PurchaseReturnListPage,
}));
const SupplierPayablesPage = lazy(async () => ({
  default: (await import("../pages/SupplierPayablesPage")).SupplierPayablesPage,
}));
const SupplierPayableDetailPage = lazy(async () => ({
  default: (await import("../pages/SupplierPayableDetailPage")).SupplierPayableDetailPage,
}));
const KasPage = lazy(async () => ({
  default: (await import("../pages/KasPage")).KasPage,
}));
const ReceivablesPage = lazy(async () => ({
  default: (await import("../pages/ReceivablesPage")).ReceivablesPage,
}));
const ReceivableDetailPage = lazy(async () => ({
  default: (await import("../pages/ReceivableDetailPage")).ReceivableDetailPage,
}));
const AturPinPage = lazy(async () => ({
  default: (await import("../pages/AturPinPage")).AturPinPage,
}));
const ResetPinPage = lazy(async () => ({
  default: (await import("../pages/ResetPinPage")).ResetPinPage,
}));
const SalesHistoryPage = lazy(async () => ({
  default: (await import("../pages/SalesHistoryPage")).SalesHistoryPage,
}));
const SaleDetailPage = lazy(async () => ({
  default: (await import("../pages/SaleDetailPage")).SaleDetailPage,
}));
const SaleReturnPage = lazy(async () => ({
  default: (await import("../pages/SaleReturnPage")).SaleReturnPage,
}));
const SaleVoidPage = lazy(async () => ({
  default: (await import("../pages/SaleVoidPage")).SaleVoidPage,
}));
const SaleReturnDetailPage = lazy(async () => ({
  default: (await import("../pages/SaleReturnDetailPage")).SaleReturnDetailPage,
}));
const SaleVoidDetailPage = lazy(async () => ({
  default: (await import("../pages/SaleVoidDetailPage")).SaleVoidDetailPage,
}));
const LedgerPage = lazy(async () => ({
  default: (await import("../pages/LedgerPage")).LedgerPage,
}));
const JournalDetailPage = lazy(async () => ({
  default: (await import("../pages/JournalDetailPage")).JournalDetailPage,
}));

export function AuthenticatedRoutes() {
  return (
    <CashierSessionProvider>
      <Suspense fallback={<LoadingScreen label="Memuat halaman..." />}>
        <Routes>
          <Route element={<AppShell />}>
          <Route
            path="/"
            element={
              <RoleRoute allow={ALL_ROLES}>
                <HomePage />
              </RoleRoute>
            }
          />
          <Route
            path="/kasir"
            element={
              <RoleRoute allow={getMenuItem("cashier").roles}>
                <KasirPage />
              </RoleRoute>
            }
          />
          <Route
            path="/penjualan"
            element={
              <RoleRoute allow={getMenuItem("cashier").roles}>
                <SalesHistoryPage />
              </RoleRoute>
            }
          />
          <Route
            path="/penjualan/retur/:returnId"
            element={
              <RoleRoute allow={getMenuItem("cashier").roles}>
                <SaleReturnDetailPage />
              </RoleRoute>
            }
          />
          <Route
            path="/penjualan/dibatalkan/:voidId"
            element={
              <RoleRoute allow={getMenuItem("cashier").roles}>
                <SaleVoidDetailPage />
              </RoleRoute>
            }
          />
          <Route
            path="/penjualan/:saleId/retur"
            element={
              <RoleRoute allow={getMenuItem("cashier").roles}>
                <SaleReturnPage />
              </RoleRoute>
            }
          />
          <Route
            path="/penjualan/:saleId/batal"
            element={
              <RoleRoute allow={getMenuItem("cashier").roles}>
                <SaleVoidPage />
              </RoleRoute>
            }
          />
          <Route
            path="/penjualan/:saleId"
            element={
              <RoleRoute allow={getMenuItem("cashier").roles}>
                <SaleDetailPage />
              </RoleRoute>
            }
          />
          <Route
            path="/admin"
            element={
              <RoleRoute allow={getMenuItem("management").roles}>
                <AdminPage />
              </RoleRoute>
            }
          />
          <Route
            path="/produk"
            element={
              <RoleRoute allow={getMenuItem("products").roles}>
                <ProductsPage />
              </RoleRoute>
            }
          />
          <Route
            path="/produk/:productId"
            element={
              <RoleRoute allow={getMenuItem("products").roles}>
                <ProductDetailPage />
              </RoleRoute>
            }
          />
          <Route
            path="/supplier"
            element={
              <RoleRoute allow={getMenuItem("suppliers").roles}>
                <SuppliersPage />
              </RoleRoute>
            }
          />
          <Route
            path="/supplier/:supplierId"
            element={
              <RoleRoute allow={getMenuItem("suppliers").roles}>
                <SupplierDetailPage />
              </RoleRoute>
            }
          />
          <Route
            path="/pelanggan"
            element={
              <RoleRoute allow={getMenuItem("customers").roles}>
                <CustomersPage />
              </RoleRoute>
            }
          />
          <Route
            path="/pelanggan/:customerId"
            element={
              <RoleRoute allow={getMenuItem("customers").roles}>
                <CustomersPage />
              </RoleRoute>
            }
          />
          <Route
            path="/stok/awal"
            element={
              <RoleRoute allow={["ADMIN"]}>
                <StockOpeningPage />
              </RoleRoute>
            }
          />
          <Route
            path="/stok/pindah/riwayat/:transferId"
            element={
              <RoleRoute allow={["OWNER", "ADMIN"]}>
                <StockTransferDetailPage />
              </RoleRoute>
            }
          />
          <Route
            path="/stok/pindah/riwayat"
            element={
              <RoleRoute allow={["OWNER", "ADMIN"]}>
                <StockTransferHistoryPage />
              </RoleRoute>
            }
          />
          <Route
            path="/stok/pindah"
            element={
              <RoleRoute allow={["ADMIN"]}>
                <StockTransferPage />
              </RoleRoute>
            }
          />
          <Route
            path="/stok/permintaan"
            element={
              <RoleRoute allow={getMenuItem("stock").roles}>
                <StockRequestsPage />
              </RoleRoute>
            }
          />
          <Route
            path="/stok/opname/:countId"
            element={
              <RoleRoute allow={["OWNER", "ADMIN"]}>
                <StockCountDetailPage />
              </RoleRoute>
            }
          />
          <Route
            path="/stok/opname"
            element={
              <RoleRoute allow={["OWNER", "ADMIN"]}>
                <StockCountsPage />
              </RoleRoute>
            }
          />
          <Route
            path="/stok/peringatan"
            element={
              <RoleRoute allow={getMenuItem("stock").roles}>
                <StockWarningsPage />
              </RoleRoute>
            }
          />
          <Route
            path="/stok/:productId"
            element={
              <RoleRoute allow={["OWNER", "ADMIN"]}>
                <StockDetailPage />
              </RoleRoute>
            }
          />
          <Route
            path="/stok"
            element={
              <RoleRoute allow={getMenuItem("stock").roles}>
                <StockListPage />
              </RoleRoute>
            }
          />
          <Route
            path="/pembelian/baru"
            element={
              <RoleRoute allow={["ADMIN"]}>
                <PurchaseCreatePage />
              </RoleRoute>
            }
          />
          <Route
            path="/pembelian/utang/:supplierId"
            element={
              <RoleRoute allow={["OWNER", "ADMIN"]}>
                <SupplierPayableDetailPage />
              </RoleRoute>
            }
          />
          <Route
            path="/pembelian/utang"
            element={
              <RoleRoute allow={["OWNER", "ADMIN"]}>
                <SupplierPayablesPage />
              </RoleRoute>
            }
          />
          <Route
            path="/pembelian/:purchaseId/retur"
            element={
              <RoleRoute allow={["ADMIN"]}>
                <PurchaseReturnPage />
              </RoleRoute>
            }
          />
          <Route
            path="/pembelian/retur/:returnId"
            element={
              <RoleRoute allow={["OWNER", "ADMIN"]}>
                <PurchaseReturnDetailPage />
              </RoleRoute>
            }
          />
          <Route
            path="/pembelian/retur"
            element={
              <RoleRoute allow={["OWNER", "ADMIN"]}>
                <PurchaseReturnListPage />
              </RoleRoute>
            }
          />
          <Route
            path="/pembelian/:purchaseId"
            element={
              <RoleRoute allow={getMenuItem("purchases").roles}>
                <PurchaseDetailPage />
              </RoleRoute>
            }
          />
          <Route
            path="/pembelian"
            element={
              <RoleRoute allow={getMenuItem("purchases").roles}>
                <PurchasesPage />
              </RoleRoute>
            }
          />
          <Route
            path="/kas"
            element={
              <RoleRoute allow={getMenuItem("kas").roles}>
                <KasPage />
              </RoleRoute>
            }
          />
          <Route
            path="/piutang"
            element={
              <RoleRoute allow={getMenuItem("receivables").roles}>
                <ReceivablesPage />
              </RoleRoute>
            }
          />
          <Route
            path="/piutang/:customerId"
            element={
              <RoleRoute allow={getMenuItem("receivables").roles}>
                <ReceivableDetailPage />
              </RoleRoute>
            }
          />
          <Route
            path="/akun/pin"
            element={
              <RoleRoute allow={ALL_ROLES}>
                <AturPinPage />
              </RoleRoute>
            }
          />
          <Route
            path="/akun/reset-pin"
            element={
              <RoleRoute allow={["OWNER", "ADMIN"]}>
                <ResetPinPage />
              </RoleRoute>
            }
          />
          <Route
            path="/keuangan/jurnal/:entryId"
            element={
              <RoleRoute allow={getMenuItem("ledger").roles}>
                <JournalDetailPage />
              </RoleRoute>
            }
          />
          <Route
            path="/keuangan"
            element={
              <RoleRoute allow={getMenuItem("ledger").roles}>
                <LedgerPage />
              </RoleRoute>
            }
          />
          <Route
            path="/harga-khusus"
            element={
              <RoleRoute allow={getMenuItem("special-prices").roles}>
                <ComingSoonPage
                  title="Harga Khusus"
                  description="Modul harga khusus belum tersedia."
                />
              </RoleRoute>
            }
          />
          <Route path="*" element={<NotFoundPage />} />
        </Route>
      </Routes>
      </Suspense>
    </CashierSessionProvider>
  );
}
