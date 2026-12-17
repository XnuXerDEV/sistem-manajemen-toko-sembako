import { useCallback, useEffect, useState, type FormEvent } from "react";
import { KeyRound } from "lucide-react";
import { Link } from "react-router-dom";
import { useAuth } from "../auth/useAuth";
import { ROLE_LABELS } from "../components/RoleRoute";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { ErrorState } from "../components/ui/ErrorState";
import { TextareaField } from "../components/ui/FormFields";
import { Modal } from "../components/ui/Modal";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import { ApprovalServiceError, pinResetForUser } from "../services/approvalService";
import { supabase } from "../lib/supabase";
import type { RoleCode } from "../auth/types";

interface ProfileRow {
  userId: string;
  fullName: string;
  role: RoleCode | string;
  isActive: boolean;
}

function canReset(target: ProfileRow, actorId: string, actorRole: RoleCode): boolean {
  if (target.userId === actorId) return false;
  if (actorRole === "OWNER") return true;
  if (actorRole === "ADMIN") return target.role === "CASHIER";
  return false;
}

export function ResetPinPage() {
  const { user } = useAuth();
  const actorId = user?.id ?? "";
  const actorRole: RoleCode = user?.role ?? "CASHIER";

  const [profiles, setProfiles] = useState<ProfileRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [reload, setReload] = useState(0);

  const [target, setTarget] = useState<ProfileRow | null>(null);
  const [reason, setReason] = useState("");
  const [dialogError, setDialogError] = useState<string | null>(null);
  const [submitting, setSubmitting] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);

  const load = useCallback(async () => {
    setLoading(true);
    setLoadError(null);
    try {
      const { data, error } = await supabase
        .from("profiles")
        .select("user_id, full_name, role_code, is_active")
        .order("full_name", { ascending: true });
      if (error) throw new Error(error.message);
      setProfiles(
        (data ?? []).map((row) => ({
          userId: String((row as Record<string, unknown>).user_id),
          fullName: String((row as Record<string, unknown>).full_name),
          role: String((row as Record<string, unknown>).role_code),
          isActive: Boolean((row as Record<string, unknown>).is_active),
        })),
      );
    } catch (cause) {
      setLoadError(
        cause instanceof Error ? cause.message : "Gagal memuat daftar pengguna.",
      );
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load, reload]);

  const openDialog = (profile: ProfileRow) => {
    setTarget(profile);
    setReason("");
    setDialogError(null);
  };

  const closeDialog = () => {
    if (submitting) return;
    setTarget(null);
    setReason("");
    setDialogError(null);
  };

  const handleReset = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (!target) return;
    setDialogError(null);
    if (reason.trim().length < 3) {
      setDialogError("Alasan reset PIN wajib diisi minimal 3 karakter.");
      return;
    }
    setSubmitting(true);
    try {
      await pinResetForUser({ userId: target.userId, reason: reason.trim() });
      setTarget(null);
      setReason("");
      setNotice("Pengguna harus membuat PIN baru setelah login.");
    } catch (cause) {
      setDialogError(
        cause instanceof ApprovalServiceError
          ? cause.message
          : "Gagal mereset PIN.",
      );
    } finally {
      setSubmitting(false);
    }
  };

  if (loading) {
    return (
      <div className="mx-auto max-w-2xl space-y-3">
        <Skeleton className="h-10 w-56" />
        <Skeleton className="h-40 w-full" />
      </div>
    );
  }
  if (loadError) {
    return (
      <ErrorState
        description={loadError}
        onRetry={() => setReload((value) => value + 1)}
      />
    );
  }

  return (
    <div className="mx-auto max-w-2xl space-y-5">
      <div>
        <h1 className="text-2xl font-semibold text-on-surface">Reset PIN</h1>
        <p className="mt-1 text-sm text-on-surface-variant">
          Hapus PIN pengguna agar ia membuat PIN baru. Pemilik dapat mereset
          siapa pun selain diri sendiri; Admin hanya dapat mereset Kasir.
        </p>
      </div>

      {notice ? (
        <p
          role="status"
          className="rounded-sm border border-success/30 bg-success-container p-3 text-sm text-on-success-container"
        >
          {notice}
        </p>
      ) : null}

      <Card>
        <ul className="divide-y divide-outline-variant">
          {profiles.map((profile) => {
            const allowed = canReset(profile, actorId, actorRole);
            return (
              <li
                key={profile.userId}
                className="flex flex-wrap items-center justify-between gap-3 py-3 first:pt-0 last:pb-0"
              >
                <div className="min-w-0">
                  <p className="font-medium text-on-surface">
                    {profile.fullName}
                    {profile.userId === actorId ? " (Anda)" : ""}
                  </p>
                  <p className="text-sm text-on-surface-variant">
                    {ROLE_LABELS[profile.role as keyof typeof ROLE_LABELS] ??
                      profile.role}
                  </p>
                </div>
                <div className="flex items-center gap-2">
                  <StatusBadge kind={profile.isActive ? "success" : "neutral"}>
                    {profile.isActive ? "Aktif" : "Nonaktif"}
                  </StatusBadge>
                  {allowed ? (
                    <Button
                      variant="outlined"
                      icon={<KeyRound aria-hidden="true" size={17} />}
                      onClick={() => openDialog(profile)}
                    >
                      Reset PIN
                    </Button>
                  ) : null}
                </div>
              </li>
            );
          })}
        </ul>
      </Card>

      <Modal
        open={target !== null}
        onClose={closeDialog}
        title="Reset PIN"
        description={
          target
            ? `Reset PIN untuk ${target.fullName}. Pengguna harus membuat PIN baru setelah login.`
            : undefined
        }
        variant="warning"
      >
        <form onSubmit={(event) => void handleReset(event)} className="space-y-4">
          <TextareaField
            label="Alasan reset"
            value={reason}
            onChange={(event) => setReason(event.currentTarget.value)}
            error={dialogError ?? undefined}
            disabled={submitting}
            helperText="Minimal 3 karakter. Alasan dicatat di log audit."
          />
          <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
            <Button
              variant="outlined"
              onClick={closeDialog}
              disabled={submitting}
            >
              Batal
            </Button>
            <Button type="submit" variant="danger" disabled={submitting}>
              {submitting ? "Mereset..." : "Reset PIN"}
            </Button>
          </div>
        </form>
      </Modal>
      <p className="text-sm text-on-surface-variant">
        <Link
          to="/akun/pin"
          className="inline-flex min-h-11 items-center underline font-semibold"
        >
          Kembali ke Atur PIN
        </Link>
      </p>
    </div>
  );
}
