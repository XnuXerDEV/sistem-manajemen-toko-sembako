import { lazy, Suspense } from "react";
import { Route, Routes } from "react-router-dom";
import { ALL_ROLES } from "../auth/types";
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

export function AuthenticatedRoutes() {
  return (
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
                <ComingSoonPage
                  title="Supplier"
                  description="Pengelolaan supplier akan tersedia di tahap berikutnya."
                />
              </RoleRoute>
            }
          />
          <Route
            path="/pelanggan"
            element={
              <RoleRoute allow={getMenuItem("customers").roles}>
                <ComingSoonPage
                  title="Pelanggan"
                  description="Pengelolaan pelanggan akan tersedia di tahap berikutnya."
                />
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
  );
}
