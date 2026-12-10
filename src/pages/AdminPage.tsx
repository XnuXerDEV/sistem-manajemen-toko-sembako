import { useState } from "react";
import { forceTakeoverSession, CashierSessionError } from "../services/cashierService";
import type { ForceTakeoverResult } from "../services/cashierService";
import { reauthenticateWithPassword } from "../services/authService";
import { ensureOnline } from "../services/statusService";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { TextareaField, TextField } from "../components/ui/FormFields";
import { StatusBadge } from "../components/ui/StatusBadge";

export function AdminPage() {
  const [reason, setReason] = useState("");
  const [password, setPassword] = useState("");
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [success, setSuccess] = useState<ForceTakeoverResult | null>(null);
  const [showConfirm, setShowConfirm] = useState(false);

  const handleTakeover = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!reason.trim()) {
      setError("Alasan Force Takeover wajib diisi.");
      return;
    }
    if (!password) {
      setError("Masukkan password Anda untuk melakukan Force Takeover.");
      return;
    }

    setLoading(true);
    setError(null);
    setSuccess(null);

    try {
      if (!(await ensureOnline())) {
        throw new Error("Tidak terhubung ke server. Periksa internet lalu coba lagi.");
      }
      await reauthenticateWithPassword(password);
      const takeoverResult = await forceTakeoverSession(reason.trim());
      setSuccess(takeoverResult);
      setReason("");
      setShowConfirm(false);
    } catch (err) {
      if (err instanceof CashierSessionError) {
        setError(err.info.message);
      } else if (err instanceof Error) {
        setError(err.message);
      } else {
        setError("Gagal melakukan Force Takeover.");
      }
    } finally {
      setPassword("");
      setLoading(false);
    }
  };

  return (
    <section className="mx-auto max-w-5xl space-y-6" aria-labelledby="admin-title">
      <Card>
        <p className="text-sm font-semibold text-primary">Manajemen</p>
        <h1 id="admin-title" className="mt-2 text-2xl font-semibold text-on-surface">
          Area Manajemen &amp; Kontrol Sesi
        </h1>
        <p className="mt-3 max-w-3xl text-sm leading-6 text-on-surface-variant">
          Akses halaman ini dibatasi untuk Pemilik dan Admin. Data sensitif tetap
          dilindungi server melalui RLS dan RPC.
        </p>
      </Card>

      <Card className="border-error/30">
        <div className="mb-5 flex flex-wrap items-start justify-between gap-3">
          <div>
            <h2 className="text-lg font-semibold text-on-surface">
              Force Takeover Sesi Kasir
            </h2>
            <p className="mt-2 max-w-3xl text-sm leading-6 text-on-surface-variant">
              Gunakan saat sesi kasir terblokir atau perangkat mengalami
              masalah. Tindakan ini mencabut sesi aktif (jika ada) dan
              mengosongkan kursi agar kasir dapat membuka sesi baru. Anda tidak
              ikut memegang sesi kasir.
            </p>
          </div>
          <StatusBadge kind="warning">Tindakan tercatat</StatusBadge>
        </div>

        {error && (
          <div
            role="alert"
            className="mb-4 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
          >
            {error}
          </div>
        )}

        {success && (
          <div
            role="status"
            className="mb-4 rounded-sm border border-success/30 bg-success-container p-3 text-sm text-on-success-container"
          >
            <p className="font-semibold">Force Takeover berhasil.</p>
            <p className="mt-1">
              {success.revoked_session_id
                ? "Sesi kasir lama telah dicabut."
                : "Tidak ada sesi kasir lama yang aktif."}
            </p>
            <p>Epoch baru: {success.epoch}.</p>
            <p>Kasir kini dapat membuka sesi baru.</p>
          </div>
        )}

        {!showConfirm ? (
          <Button
            variant="danger"
            type="button"
            onClick={() => setShowConfirm(true)}
          >
            Mulai Force Takeover
          </Button>
        ) : (
          <form
            onSubmit={handleTakeover}
            className="space-y-4 rounded-sm bg-surface-container-low p-4"
          >
            <TextField
              label="Password Anda"
              type="password"
              autoComplete="current-password"
              required
              value={password}
              onChange={(event) => setPassword(event.currentTarget.value)}
            />
            <TextareaField
              label="Alasan pengambilalihan sesi (wajib untuk audit)"
              required
              value={reason}
              onChange={(event) => setReason(event.currentTarget.value)}
              placeholder="Contoh: Kasir pulang tanpa logout / perangkat kasir mengalami crash"
            />

            <div className="flex flex-wrap gap-3">
              <Button
                type="submit"
                disabled={loading}
                variant="danger"
              >
                {loading ? "Memproses..." : "Konfirmasi & Ambil Alih"}
              </Button>
              <Button
                type="button"
                disabled={loading}
                onClick={() => {
                  setShowConfirm(false);
                  setError(null);
                }}
                variant="outlined"
              >
                Batal
              </Button>
            </div>
          </form>
        )}
      </Card>
    </section>
  );
}
