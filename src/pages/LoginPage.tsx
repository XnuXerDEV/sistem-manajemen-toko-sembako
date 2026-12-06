import React, { useState } from "react";
import { useAuth } from "../auth/useAuth";
import { LoginFailedError } from "../services/authService";

/**
 * LoginPage: Antarmuka masuk pengguna.
 * Saat ini fokus pada Password sesuai instruksi, dengan persiapan struktur PIN.
 */

export function LoginPage() {
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);
  const [mode, setMode] = useState<"password" | "pin">("password");

  const { login } = useAuth();

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (mode === "pin") {
      setError("Login PIN sedang dalam pengembangan (menunggu Edge Function).");
      return;
    }

    setError(null);
    setLoading(true);

    try {
      await login(email, password);
      // Redirect ditangani oleh App.tsx melalui perubahan status auth
    } catch (err) {
      if (err instanceof LoginFailedError) {
        setError(err.info.message);
      } else {
        setError("Terjadi kesalahan sistem saat mencoba masuk.");
      }
    } finally {
      setLoading(false);
    }
  };

  return (
    <div className="flex min-h-screen items-center justify-center bg-gray-100 p-4">
      <div className="w-full max-w-md rounded-lg bg-white p-8 shadow-md">
        <div className="mb-8 text-center">
          <h1 className="text-2xl font-bold text-gray-900">Toko Sembako</h1>
          <p className="text-gray-600">Sistem Manajemen Operasional</p>
        </div>

        {/* Toggle Mode */}
        <div className="mb-6 flex rounded-md bg-gray-100 p-1">
          <button
            onClick={() => setMode("password")}
            className={`flex-1 rounded-md py-2 text-sm font-medium transition-all ${
              mode === "password" ? "bg-white shadow-sm" : "text-gray-500 hover:text-gray-700"
            }`}
          >
            Password
          </button>
          <button
            onClick={() => setMode("pin")}
            className={`flex-1 rounded-md py-2 text-sm font-medium transition-all ${
              mode === "pin" ? "bg-white shadow-sm" : "text-gray-500 hover:text-gray-700"
            }`}
          >
            PIN
          </button>
        </div>

        {error && (
          <div className="mb-4 rounded-md bg-red-50 p-3 text-sm text-red-700">
            {error}
          </div>
        )}

        <form onSubmit={handleSubmit} className="space-y-4">
          {mode === "password" ? (
            <>
              <div>
                <label
                  htmlFor="login-email"
                  className="block text-sm font-medium text-gray-700"
                >
                  Email
                </label>
                <input
                  id="login-email"
                  type="email"
                  required
                  value={email}
                  onChange={(e) => setEmail(e.target.value)}
                  className="mt-1 block w-full rounded-md border border-gray-300 px-3 py-2 shadow-sm focus:border-blue-500 focus:outline-none focus:ring-blue-500"
                  placeholder="nama@email.com"
                />
              </div>
              <div>
                <label
                  htmlFor="login-password"
                  className="block text-sm font-medium text-gray-700"
                >
                  Password
                </label>
                <input
                  id="login-password"
                  type="password"
                  required
                  value={password}
                  onChange={(e) => setPassword(e.target.value)}
                  className="mt-1 block w-full rounded-md border border-gray-300 px-3 py-2 shadow-sm focus:border-blue-500 focus:outline-none focus:ring-blue-500"
                  placeholder="••••••••"
                />
              </div>
            </>
          ) : (
            <div className="py-4 text-center">
              <div className="mb-4 text-4xl">🔢</div>
              <p className="text-sm text-gray-500">Antarmuka Keypad PIN akan muncul di sini.</p>
            </div>
          )}

          <button
            type="submit"
            disabled={loading}
            className="w-full rounded-md bg-blue-600 px-4 py-2 font-semibold text-white shadow-sm hover:bg-blue-700 focus:outline-none focus:ring-2 focus:ring-blue-500 focus:ring-offset-2 disabled:opacity-50"
          >
            {loading ? "Memproses..." : "Masuk"}
          </button>
        </form>
      </div>
    </div>
  );
}
