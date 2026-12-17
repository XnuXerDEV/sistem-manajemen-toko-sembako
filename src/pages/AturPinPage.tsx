import { useCallback, useEffect, useState, type FormEvent } from "react";
import { Link } from "react-router-dom";
import { KeyRound, Lock } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { TextField } from "../components/ui/FormFields";
import { ErrorState } from "../components/ui/ErrorState";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  ApprovalServiceError,
  pinSet,
  pinStatus,
  type PinStatus,
} from "../services/approvalService";
import { reauthenticateWithPassword } from "../services/authService";
import { formatDateTimeWIB } from "../utils/formatters";
import { validatePinFormat } from "../utils/pinValidation";

function formatDateOnlyWIB(value: string): string {
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(value);
  if (!match) return value;
  const utc = new Date(value);
  if (Number.isNaN(utc.getTime())) return `${match[3]}-${match[2]}-${match[1]}`;
  const wib = new Date(utc.getTime() + 7 * 60 * 60 * 1000);
  const day = String(wib.getUTCDate()).padStart(2, "0");
  const month = String(wib.getUTCMonth() + 1).padStart(2, "0");
  const year = wib.getUTCFullYear();
  return `${day}-${month}-${year}`;
}

function validateSixDigits(value: string, label: string): string | null {
  if (!/^\d{6}$/.test(value)) return `${label} harus tepat 6 digit angka.`;
  return null;
}

export function AturPinPage() {
  const { user } = useAuth();
  const actorRole = user?.role;
  const canManageUsers = actorRole === "OWNER" || actorRole === "ADMIN";
  const [status, setStatus] = useState<PinStatus | null>(null);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [reload, setReload] = useState(0);

  const [currentPin, setCurrentPin] = useState("");
  const [newPin, setNewPin] = useState("");
  const [confirmPin, setConfirmPin] = useState("");
  const [password, setPassword] = useState("");
  const [needsPassword, setNeedsPassword] = useState(false);
  const [verifiedForNewPin, setVerifiedForNewPin] = useState(false);
  const [formError, setFormError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const [lockedSeconds, setLockedSeconds] = useState(0);

  const load = useCallback(async () => {
    setLoading(true);
    setLoadError(null);
    try {
      const result = await pinStatus();
      setStatus(result);
      setLockedSeconds(result.locked ? result.lockedSecondsRemaining : 0);
    } catch (cause) {
      setLoadError(
        cause instanceof Error ? cause.message : "Gagal memuat status PIN.",
      );
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load, reload]);

  useEffect(() => {
    if (lockedSeconds <= 0) return;
    const timer = window.setInterval(() => {
      setLockedSeconds((value) => (value <= 1 ? 0 : value - 1));
    }, 1000);
    return () => window.clearInterval(timer);
  }, [lockedSeconds > 0]);

  const clearSecrets = () => {
    setCurrentPin("");
    setNewPin("");
    setConfirmPin("");
    setPassword("");
  };

  const handleReauth = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setFormError(null);
    setNotice(null);
    if (!password) {
      setFormError("Password wajib diisi.");
      return;
    }
    setSaving(true);
    try {
      const entered = password;
      setPassword("");
      await reauthenticateWithPassword(entered);
      setNeedsPassword(false);
      if (status && !status.hasPin) {
        setVerifiedForNewPin(true);
        // Lanjut ke pembuatan PIN pertama setelah verifikasi ulang.
        setNotice("Password benar. Buat PIN 6 digit Anda.");
      } else {
        setNotice("Password benar. Tekan Simpan untuk mengganti PIN.");
      }
    } catch (cause) {
      setFormError(cause instanceof Error ? cause.message : "Password salah.");
    } finally {
      setSaving(false);
    }
  };

  const submitPin = async (withCurrentPin: boolean) => {
    setFormError(null);
    setNotice(null);

    if (withCurrentPin) {
      const currentError = validateSixDigits(currentPin, "PIN saat ini");
      if (currentError) {
        setFormError(currentError);
        return;
      }
    }
    const formatError = validatePinFormat(newPin);
    if (formatError) {
      setFormError(formatError);
      return;
    }
    if (newPin !== confirmPin) {
      setFormError("Konfirmasi PIN tidak cocok.");
      return;
    }

    setSaving(true);
    const newPinToSend = newPin;
    const currentPinToSend = withCurrentPin ? currentPin : null;
    setCurrentPin("");
    setNewPin("");
    setConfirmPin("");
    try {
      await pinSet({ newPin: newPinToSend, currentPin: currentPinToSend });
      setNeedsPassword(false);
      setNotice("PIN berhasil disimpan.");
      setReload((value) => value + 1);
    } catch (cause) {
      if (cause instanceof ApprovalServiceError) {
        const remaining = cause.details?.locked_seconds_remaining;
        if (typeof remaining === "number" && remaining > 0) {
          setLockedSeconds(Math.ceil(remaining));
          setFormError(
            `PIN terkunci. Coba lagi dalam ${Math.ceil(remaining)} detik.`,
          );
        } else if (cause.code === "AUTH3") {
          setNeedsPassword(true);
          setFormError(
            cause.message ||
              "Masukkan ulang password Anda sebelum membuat atau mengganti PIN.",
          );
        } else {
          setFormError(cause.message || "Gagal menyimpan PIN.");
        }
      } else {
        setFormError("Gagal menyimpan PIN.");
      }
    } finally {
      setSaving(false);
    }
  };

  if (loading && !status) {
    return (
      <div className="mx-auto max-w-xl space-y-3">
        <Skeleton className="h-10 w-48" />
        <Skeleton className="h-32 w-full" />
      </div>
    );
  }

  if (loadError && !status) {
    return (
      <ErrorState
        description={loadError}
        onRetry={() => setReload((value) => value + 1)}
      />
    );
  }

  const hasPin = status?.hasPin ?? false;
  const locked = lockedSeconds > 0;
  const showPasswordStep = needsPassword || (!hasPin && !verifiedForNewPin);

  const handleSubmit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    void submitPin(hasPin);
  };

  return (
    <div className="mx-auto max-w-xl space-y-5">
      <div>
        <h1 className="text-2xl font-semibold text-on-surface">Atur PIN</h1>
        <p className="mt-1 text-sm text-on-surface-variant">
          PIN 6 digit dipakai untuk membuka/menutup kas dan persetujuan.
        </p>
      </div>

      <Card>
        <div className="flex flex-wrap items-center gap-3">
          <span className="inline-flex size-10 items-center justify-center rounded-full bg-surface-container text-on-surface-variant">
            <KeyRound aria-hidden="true" size={20} />
          </span>
          <div className="min-w-0 flex-1">
            <p className="text-sm font-semibold text-on-surface">Status PIN</p>
            {!hasPin ? (
              <p className="mt-1 text-sm text-on-surface-variant">
                Belum ada PIN.
              </p>
            ) : locked ? (
              <p className="mt-1 text-sm text-error" role="status">
                Terkunci — coba lagi dalam {lockedSeconds} detik.
              </p>
            ) : (
              <p className="mt-1 text-sm text-on-surface-variant">
                PIN aktif sejak{" "}
                {status?.pinUpdatedAt
                  ? formatDateOnlyWIB(status.pinUpdatedAt)
                  : "—"}{" "}
                ({status?.pinUpdatedAt
                  ? formatDateTimeWIB(status.pinUpdatedAt)
                  : "—"})
              </p>
            )}
          </div>
          <StatusBadge
            kind={!hasPin ? "neutral" : locked ? "warning" : "success"}
          >
            {!hasPin ? "Belum ada PIN" : locked ? "Terkunci" : "Aktif"}
          </StatusBadge>
        </div>
      </Card>

      {formError ? (
        <p
          role="alert"
          className="rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
        >
          {formError}
        </p>
      ) : null}
      {notice ? (
        <p
          role="status"
          className="rounded-sm border border-success/30 bg-success-container p-3 text-sm text-on-success-container"
        >
          {notice}
        </p>
      ) : null}

      {showPasswordStep ? (
        <Card>
          <form onSubmit={(event) => void handleReauth(event)} className="space-y-4">
            <div className="flex items-start gap-2">
              <Lock aria-hidden="true" size={18} className="mt-0.5 text-on-surface-variant" />
              <p className="text-sm leading-6 text-on-surface-variant">
                Masukkan ulang password akun untuk melanjutkan. Password tidak
                disimpan setelah dikirim.
              </p>
            </div>
            <TextField
              label="Password akun"
              type="password"
              autoComplete="current-password"
              value={password}
              onChange={(event) => setPassword(event.currentTarget.value)}
              disabled={saving}
            />
            <Button type="submit" disabled={saving} className="w-full">
              {saving ? "Memverifikasi..." : "Verifikasi Password"}
            </Button>
          </form>
        </Card>
      ) : !hasPin ? (
        <Card>
          <form onSubmit={handleSubmit} className="space-y-4">
            <p className="text-sm leading-6 text-on-surface-variant">
              Buat PIN 6 digit pertama Anda. Hindari angka berurutan, berulang,
              atau mudah ditebak.
            </p>
            <TextField
              label="PIN baru"
              type="password"
              inputMode="numeric"
              autoComplete="off"
              maxLength={6}
              value={newPin}
              onChange={(event) =>
                setNewPin(event.currentTarget.value.replace(/\D/g, ""))
              }
              disabled={saving || locked}
            />
            <TextField
              label="Konfirmasi PIN baru"
              type="password"
              inputMode="numeric"
              autoComplete="off"
              maxLength={6}
              value={confirmPin}
              onChange={(event) =>
                setConfirmPin(event.currentTarget.value.replace(/\D/g, ""))
              }
              disabled={saving || locked}
            />
            {locked ? (
              <p role="alert" className="text-sm text-error">
                PIN terkunci. Coba lagi dalam {lockedSeconds} detik.
              </p>
            ) : null}
            <Button type="submit" disabled={saving || locked} className="w-full">
              {saving ? "Menyimpan PIN..." : "Buat PIN"}
            </Button>
            <Button
              variant="outlined"
              className="w-full"
              onClick={() => {
                clearSecrets();
                setNeedsPassword(true);
                setFormError(null);
              }}
              disabled={saving}
            >
              Verifikasi Password Dulu
            </Button>
          </form>
        </Card>
      ) : (
        <Card>
          <form onSubmit={handleSubmit} className="space-y-4">
            <TextField
              label="PIN saat ini"
              type="password"
              inputMode="numeric"
              autoComplete="off"
              maxLength={6}
              value={currentPin}
              onChange={(event) =>
                setCurrentPin(event.currentTarget.value.replace(/\D/g, ""))
              }
              disabled={saving || locked}
            />
            <TextField
              label="PIN baru"
              type="password"
              inputMode="numeric"
              autoComplete="off"
              maxLength={6}
              value={newPin}
              onChange={(event) =>
                setNewPin(event.currentTarget.value.replace(/\D/g, ""))
              }
              disabled={saving || locked}
            />
            <TextField
              label="Konfirmasi PIN baru"
              type="password"
              inputMode="numeric"
              autoComplete="off"
              maxLength={6}
              value={confirmPin}
              onChange={(event) =>
                setConfirmPin(event.currentTarget.value.replace(/\D/g, ""))
              }
              disabled={saving || locked}
            />
            {locked ? (
              <p role="alert" className="text-sm text-error">
                PIN terkunci. Coba lagi dalam {lockedSeconds} detik.
              </p>
            ) : null}
            <Button type="submit" disabled={saving || locked} className="w-full">
              {saving ? "Menyimpan PIN..." : "Ganti PIN"}
            </Button>
            <Button
              variant="outlined"
              className="w-full"
              onClick={() => {
                clearSecrets();
                setNeedsPassword(true);
                setFormError(null);
              }}
              disabled={saving}
            >
              Verifikasi Password Dulu
            </Button>
          </form>
        </Card>
      )}

      {canManageUsers ? (
        <Card className="border-warning/40 bg-warning-container/40 p-3">
          <h2 className="text-lg font-semibold text-on-surface mb-2">
            Kelola PIN pengguna
          </h2>
          <p className="text-sm text-on-surface-variant mb-3">
            Reset PIN pengguna lain agar mereka membuat PIN baru setelah login.
          </p>
          <Link
            to="/akun/reset-pin"
            className="inline-flex min-h-11 items-center gap-2 rounded-sm bg-warning px-4 font-semibold text-on-warning hover:bg-warning-container"
          >
            <KeyRound aria-hidden="true" size={17} />
            Reset PIN Pengguna
          </Link>
        </Card>
      ) : null}

      <p className="text-sm text-on-surface-variant">
        <Link to="/" className="underline">
          Kembali ke Beranda
        </Link>
      </p>
    </div>
  );
}
