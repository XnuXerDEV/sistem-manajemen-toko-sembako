import { BrowserRouter, Navigate, Route, Routes } from "react-router-dom";
import { AuthProvider } from "./auth/AuthProvider";
import { useAuth } from "./auth/useAuth";
import { AppShell } from "./components/AppShell";
import { RoleRoute } from "./components/RoleRoute";
import { LoadingScreen } from "./components/LoadingScreen";
import { ConnectionGuard } from "./components/ConnectionGuard";
import { LoginPage } from "./pages/LoginPage";
import { HomePage } from "./pages/HomePage";
import { KasirPage } from "./pages/KasirPage";
import { AdminPage } from "./pages/AdminPage";
import { NotFoundPage } from "./pages/NotFoundPage";
import { ALL_ROLES } from "./auth/types";

function LoginGate() {
  const { status } = useAuth();

  if (status === "authenticated") {
    return <Navigate to="/" replace />;
  }

  return <LoginPage />;
}

function AppRoutes() {
  const { status } = useAuth();

  if (status === "checking") {
    return <LoadingScreen label="Memeriksa sesi..." />;
  }

  return (
    <Routes>
      <Route path="/login" element={<LoginGate />} />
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
            <RoleRoute allow={["CASHIER"]}>
              <KasirPage />
            </RoleRoute>
          }
        />
        <Route
          path="/admin"
          element={
            <RoleRoute allow={["OWNER", "ADMIN"]}>
              <AdminPage />
            </RoleRoute>
          }
        />
        <Route path="*" element={<NotFoundPage />} />
      </Route>
    </Routes>
  );
}

export default function App() {
  return (
    <BrowserRouter>
      <AuthProvider>
        <ConnectionGuard>
          <AppRoutes />
        </ConnectionGuard>
      </AuthProvider>
    </BrowserRouter>
  );
}
