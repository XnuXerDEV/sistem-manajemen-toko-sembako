import { lazy, Suspense } from "react";
import { BrowserRouter, Navigate, Route, Routes } from "react-router-dom";
import { useAuth } from "./auth/useAuth";
import { LoadingScreen } from "./components/LoadingScreen";
const AuthProvider = lazy(async () => ({
  default: (await import("./auth/AuthProvider")).AuthProvider,
}));
const ConnectionGuard = lazy(async () => ({
  default: (await import("./components/ConnectionGuard")).ConnectionGuard,
}));
const AuthenticatedRoutes = lazy(async () => ({
  default: (await import("./routes/AuthenticatedRoutes")).AuthenticatedRoutes,
}));
const LoginPage = lazy(async () => ({
  default: (await import("./pages/LoginPage")).LoginPage,
}));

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
    <Suspense fallback={<LoadingScreen label="Memuat halaman..." />}>
      <Routes>
        <Route path="/login" element={<LoginGate />} />
        <Route path="/*" element={<AuthenticatedRoutes />} />
      </Routes>
    </Suspense>
  );
}

export default function App() {
  return (
    <BrowserRouter>
      <Suspense fallback={<LoadingScreen label="Menyiapkan aplikasi..." />}>
        <AuthProvider>
          <ConnectionGuard>
            <AppRoutes />
          </ConnectionGuard>
        </AuthProvider>
      </Suspense>
    </BrowserRouter>
  );
}
