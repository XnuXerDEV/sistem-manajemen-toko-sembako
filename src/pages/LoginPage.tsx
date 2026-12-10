import { useState, type FormEvent } from "react";
import { Store } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { LoginFailedError } from "../services/authService";
import { Button } from "../components/ui/Button";
import { TextField } from "../components/ui/FormFields";

export function LoginPage() {
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);
  const { login } = useAuth();

  const handleSubmit = async (event: FormEvent) => {
    event.preventDefault();
    setError(null);
    setLoading(true);

    try {
      await login(email, password);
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
    <main className="flex min-h-screen items-center justify-center bg-background px-4 py-8">
      <section className="w-full max-w-md rounded-lg border border-outline-variant bg-surface-container-lowest p-6 sm:p-8">
        <header className="mb-8 flex flex-col items-center text-center">
          <span className="mb-4 inline-flex size-14 items-center justify-center rounded-md bg-primary text-on-primary">
            <Store aria-hidden="true" size={28} />
          </span>
          <h1 className="text-2xl font-semibold tracking-tight text-on-surface">
            Toko Sembako
          </h1>
          <p className="mt-2 text-sm text-on-surface-variant">
            Sistem Manajemen Toko
          </p>
        </header>

        {error ? (
          <div
            role="alert"
            className="mb-5 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
          >
            {error}
          </div>
        ) : null}

        <form onSubmit={handleSubmit} className="flex flex-col gap-5">
          <TextField
            label="Email"
            type="email"
            autoComplete="username"
            placeholder="nama@tokosembako.id"
            required
            value={email}
            onChange={(event) => setEmail(event.currentTarget.value)}
          />
          <TextField
            label="Password"
            type="password"
            autoComplete="current-password"
            placeholder="Masukkan password"
            required
            value={password}
            onChange={(event) => setPassword(event.currentTarget.value)}
          />
          <Button type="submit" disabled={loading} className="mt-1 w-full">
            {loading ? "Memproses..." : "Masuk"}
          </Button>
        </form>
      </section>
    </main>
  );
}
