import { useState, type FormEvent } from "react";
import { useLocation, useNavigate } from "react-router-dom";
import { useAuth } from "../auth/useAuth";
import { LoginFailedError } from "../services/authService";
import type { UnauthenticatedReason } from "../auth/types";

const REASON_MESSAGE: Record<
  Exclude<UnauthenticatedReason, null>,
  string
> = {
  "logged-out": "Anda telah keluar dari aplikasi.",
  "session-expired":
    "Sesi Anda telah berakhir. Silakan masuk kembali untuk melanjutkan.",
  "profile-unavailable":
    "Profil tidak ditemukan atau tidak aktif. Hubungi pemilik toko.",
};

const DEFAULT_LOGIN_ERROR =
  "Gagal masuk. Periksa email dan kata sandi, lalu coba lagi.";

export function LoginPage() {
  const { login, unauthenticatedReason } = useAuth();
  const navigate = useNavigate();
  const location = useLocation();

  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const reasonMessage =
    unauthenticatedReason !== null && !error
      ? REASON_MESSAGE[unauthenticatedReason]
      : null;

  const from =
    typeof location.state === "object" &&
    location.state !== null &&
    "from" in location.state &&
    typeof location.state.from === "string"
      ? location.state.from
      : "/";

  const handleSubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setError(null);
    setSubmitting(true);

    try {
      await login(email.trim(), password);
      navigate(from, { replace: true });
    } catch (caught) {
      if (caught instanceof LoginFailedError) {
        setError(caught.info.message);
      } else {
        setError(DEFAULT_LOGIN_ERROR);
      }
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <main className="app-shell">
      <section className="welcome-card login-card" aria-labelledby="login-title">
        <div className="brand-mark" aria-hidden="true">
          <span>TS</span>
        </div>

        <p className="eyebrow">SISTEM MANAJEMEN TOKO</p>
        <h1 id="login-title">Masuk ke aplikasi</h1>
        <p className="description">
          Gunakan akun yang diberikan pemilik toko. Pendaftaran mandiri tidak
          tersedia.
        </p>

        {reasonMessage ? (
          <div className="alert alert--info" role="status">
            {reasonMessage}
          </div>
        ) : null}

        <form className="auth-form" onSubmit={handleSubmit}>
          <div className="field">
            <label className="field-label" htmlFor="login-email">
              Email
            </label>
            <input
              id="login-email"
              className="field-input"
              type="email"
              autoComplete="username"
              required
              value={email}
              onChange={(event) => setEmail(event.target.value)}
              disabled={submitting}
            />
          </div>

          <div className="field">
            <label className="field-label" htmlFor="login-password">
              Kata sandi
            </label>
            <input
              id="login-password"
              className="field-input"
              type="password"
              autoComplete="current-password"
              required
              value={password}
              onChange={(event) => setPassword(event.target.value)}
              disabled={submitting}
            />
          </div>

          {error ? (
            <div className="alert alert--error" role="alert">
              {error}
            </div>
          ) : null}

          <button
            type="submit"
            className="btn-primary"
            disabled={submitting || email.trim().length === 0 || password.length === 0}
          >
            {submitting ? "Memproses..." : "Masuk"}
          </button>
        </form>
      </section>

      <footer className="app-footer">
        Tahap fondasi proyek · Autentikasi via Supabase Auth
      </footer>
    </main>
  );
}
