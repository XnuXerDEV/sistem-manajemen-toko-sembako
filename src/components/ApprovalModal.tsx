import { useCallback, useEffect, useState } from "react";
import { ShieldCheck } from "lucide-react";
import {
  approvalApproverList,
  approvalGrant,
  ApprovalServiceError,
  type ApprovalAction,
  type ApprovalGrant,
  type Approver,
} from "../services/approvalService";
import { getDeviceKey } from "../services/cashierService";
import { ROLE_LABELS } from "./RoleRoute";
import { Button } from "./ui/Button";
import { Modal } from "./ui/Modal";
import { PinPad } from "./ui/PinPad";
import { Skeleton } from "./ui/Skeleton";

interface ApprovalModalProps {
  open: boolean;
  action: ApprovalAction;
  subject: Record<string, unknown>;
  amount: string | number;
  title?: string;
  description?: string;
  summary?: string;
  onApproved: (grant: ApprovalGrant) => void;
  onCancel: () => void;
}

function roleLabel(role: string): string {
  return ROLE_LABELS[role as keyof typeof ROLE_LABELS] ?? role;
}

/**
 * Modal persetujuan Pemilik/Admin dengan PIN 6 digit.
 * - Memuat daftar penyetuju (OWNER/ADMIN ber-PIN) dari server.
 * - PIN hanya berada di state memori; dibuang segera setelah dikirim.
 * - PIN salah / terkunci dihitung mundur dari `locked_seconds_remaining`.
 */
export function ApprovalModal({
  open,
  action,
  subject,
  amount,
  title = "Persetujuan Pemilik/Admin",
  description = "Minta Pemilik atau Admin memasukkan PIN 6 digit untuk menyetujui tindakan ini.",
  summary,
  onApproved,
  onCancel,
}: ApprovalModalProps) {
  const [approvers, setApprovers] = useState<Approver[]>([]);
  const [listLoading, setListLoading] = useState(false);
  const [listError, setListError] = useState<string | null>(null);
  const [approverId, setApproverId] = useState("");
  const [pin, setPin] = useState("");
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [lockedSeconds, setLockedSeconds] = useState(0);

  const loadApprovers = useCallback(async () => {
    setListLoading(true);
    setListError(null);
    try {
      const items = await approvalApproverList();
      setApprovers(items);
      setApproverId((current) =>
        items.some((item) => item.userId === current)
          ? current
          : (items[0]?.userId ?? ""),
      );
    } catch (cause) {
      setListError(
        cause instanceof Error
          ? cause.message
          : "Gagal memuat daftar penyetuju.",
      );
    } finally {
      setListLoading(false);
    }
  }, []);

  useEffect(() => {
    if (!open) return;
    setPin("");
    setError(null);
    setLockedSeconds(0);
    void loadApprovers();
  }, [open, loadApprovers]);

  useEffect(() => {
    if (!open) {
      setPin("");
      setLockedSeconds(0);
      setError(null);
    }
  }, [open]);

  useEffect(() => {
    if (lockedSeconds <= 0) return;
    const timer = window.setInterval(() => {
      setLockedSeconds((value) => (value <= 1 ? 0 : value - 1));
    }, 1000);
    return () => window.clearInterval(timer);
  }, [lockedSeconds > 0]);

  const close = () => {
    setPin("");
    onCancel();
  };

  const locked = lockedSeconds > 0;

  const handleSubmit = async () => {
    if (submitting || locked || pin.length !== 6 || !approverId) return;
    const pinToSend = pin;
    setPin("");
    setSubmitting(true);
    setError(null);
    try {
      const grant = await approvalGrant({
        approverUserId: approverId,
        pin: pinToSend,
        action,
        subject,
        amount: String(amount),
        deviceKey: getDeviceKey(),
      });
      onApproved(grant);
    } catch (cause) {
      if (cause instanceof ApprovalServiceError) {
        const remaining = cause.details?.locked_seconds_remaining;
        if (typeof remaining === "number" && remaining > 0) {
          setLockedSeconds(Math.ceil(remaining));
          setError(`PIN terkunci. Coba lagi dalam ${Math.ceil(remaining)} detik.`);
        } else if (typeof cause.details?.attempts === "number") {
          setError("PIN salah.");
        } else if (cause.code === "APR03") {
          setError("Persetujuan sudah kedaluwarsa. Minta persetujuan ulang.");
        } else {
          setError(cause.message || "Persetujuan gagal.");
        }
      } else {
        setError("Persetujuan gagal. Coba lagi.");
      }
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <Modal
      open={open}
      onClose={close}
      title={title}
      description={description}
      variant="standard"
    >
      <div className="flex flex-col gap-4">
        {summary ? (
          <p className="rounded-sm bg-surface-container-low px-3 py-2 text-sm text-on-surface">
            {summary}
          </p>
        ) : null}

        {listLoading ? (
          <Skeleton lines={2} />
        ) : listError ? (
          <div
            role="alert"
            className="flex flex-col gap-3 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
          >
            <span>{listError}</span>
            <Button variant="outlined" onClick={() => void loadApprovers()}>
              Coba lagi
            </Button>
          </div>
        ) : approvers.length === 0 ? (
          <p
            role="status"
            className="rounded-sm border border-outline-variant bg-surface-container-low p-3 text-sm text-on-surface-variant"
          >
            Belum ada Pemilik/Admin yang memiliki PIN.
          </p>
        ) : (
          <>
            <div className="flex flex-col gap-1">
              <label
                htmlFor="approval-approver"
                className="text-sm font-semibold text-on-surface"
              >
                Penyetuju
              </label>
              <select
                id="approval-approver"
                value={approverId}
                onChange={(event) => setApproverId(event.currentTarget.value)}
                disabled={submitting || locked}
                className="min-h-11 w-full rounded-sm border border-outline-variant bg-surface-container-lowest px-3 text-on-surface"
              >
                {approvers.map((approver) => (
                  <option key={approver.userId} value={approver.userId}>
                    {approver.fullName} ({roleLabel(approver.role)})
                  </option>
                ))}
              </select>
            </div>

            <PinPad
              value={pin}
              onChange={setPin}
              disabled={submitting || locked}
              label="PIN penyetuju"
            />

            {locked ? (
              <p role="alert" className="text-sm text-error">
                PIN terkunci. Coba lagi dalam {lockedSeconds} detik.
              </p>
            ) : error ? (
              <p role="alert" className="text-sm text-error">
                {error}
              </p>
            ) : null}

            <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
              <Button variant="outlined" onClick={close} disabled={submitting}>
                Batal
              </Button>
              <Button
                onClick={() => void handleSubmit()}
                disabled={
                  submitting ||
                  locked ||
                  pin.length !== 6 ||
                  !approverId
                }
                icon={<ShieldCheck aria-hidden="true" size={18} />}
              >
                {submitting ? "Memverifikasi..." : "Berikan Persetujuan"}
              </Button>
            </div>
          </>
        )}
      </div>
    </Modal>
  );
}
