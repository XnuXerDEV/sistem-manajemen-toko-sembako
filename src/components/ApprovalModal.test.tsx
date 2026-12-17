import { act, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ApprovalModal } from "./ApprovalModal";

const mocks = vi.hoisted(() => ({
  approvalApproverList: vi.fn(),
  approvalGrant: vi.fn(),
  getDeviceKey: vi.fn(() => "device-key-1"),
}));

vi.mock("../services/approvalService", () => ({
  ApprovalServiceError: class ApprovalServiceError extends Error {
    code?: string;
    details?: Record<string, unknown>;
    constructor(message: string, code?: string, details?: Record<string, unknown>) {
      super(message);
      this.code = code;
      this.details = details;
    }
  },
  approvalApproverList: mocks.approvalApproverList,
  approvalGrant: mocks.approvalGrant,
}));
vi.mock("../services/cashierService", () => ({
  getDeviceKey: mocks.getDeviceKey,
}));

function enterPin(pin: string) {
  for (const digit of pin) {
    fireEvent.click(screen.getByRole("button", { name: `Angka ${digit}` }));
  }
}

function renderModal(overrides: Partial<Parameters<typeof ApprovalModal>[0]> = {}) {
  const onApproved = vi.fn();
  const onCancel = vi.fn();
  render(
    <ApprovalModal
      open
      action="CASH_EXPENSE"
      subject={{ op: "CASH_EXPENSE", cash_session_id: "s-1" }}
      amount="10000"
      summary="Pengeluaran Rp10.000"
      onApproved={onApproved}
      onCancel={onCancel}
      {...overrides}
    />,
  );
  return { onApproved, onCancel };
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.getDeviceKey.mockReturnValue("device-key-1");
  mocks.approvalApproverList.mockResolvedValue([
    { userId: "o-1", fullName: "Bu Sri", role: "OWNER" },
    { userId: "a-1", fullName: "Pak Andi", role: "ADMIN" },
  ]);
});

afterEach(() => {
  vi.useRealTimers();
});

describe("ApprovalModal", () => {
  it("memuat daftar penyetuju, menampilkan nama dan peran", async () => {
    renderModal();
    const select = await screen.findByLabelText("Penyetuju");
    expect(select).toHaveValue("o-1");
    expect(
      screen.getByRole("option", { name: "Bu Sri (Pemilik (OWNER))" }),
    ).toBeInTheDocument();
    expect(
      screen.getByRole("option", { name: "Pak Andi (Admin (ADMIN))" }),
    ).toBeInTheDocument();
    expect(screen.queryByRole("textbox")).not.toBeInTheDocument();
  });

  it("menampilkan pesan bila belum ada penyetuju ber-PIN", async () => {
    mocks.approvalApproverList.mockResolvedValueOnce([]);
    renderModal();
    expect(
      await screen.findByText("Belum ada Pemilik/Admin yang memiliki PIN."),
    ).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Berikan Persetujuan" })).not.toBeInTheDocument();
  });

  it("menampilkan galat daftar dan bisa coba lagi", async () => {
    mocks.approvalApproverList
      .mockRejectedValueOnce(new Error("Jaringan putus."))
      .mockResolvedValueOnce([{ userId: "o-1", fullName: "Bu Sri", role: "OWNER" }]);
    renderModal();
    expect(await screen.findByText("Jaringan putus.")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    expect(await screen.findByLabelText("Penyetuju")).toBeInTheDocument();
    expect(mocks.approvalApproverList).toHaveBeenCalledTimes(2);
  });

  it("PIN salah menampilkan 'PIN salah.' tanpa meninggalkan PIN di DOM/state", async () => {
    const { ApprovalServiceError } = await import("../services/approvalService");
    mocks.approvalGrant.mockRejectedValueOnce(
      new ApprovalServiceError("Persetujuan gagal.", "MD02", { attempts: 1 }),
    );
    renderModal();
    await screen.findByLabelText("Penyetuju");
    enterPin("468135");
    fireEvent.click(screen.getByRole("button", { name: "Berikan Persetujuan" }));
    expect(await screen.findByText("PIN salah.")).toBeInTheDocument();
    expect(document.body.textContent).not.toContain("468135");
    expect(screen.getByLabelText("0 dari 6 digit terisi")).toBeInTheDocument();
  });

  it("terkunci menghitung mundur dari locked_seconds_remaining", async () => {
    const { ApprovalServiceError } = await import("../services/approvalService");
    mocks.approvalGrant.mockRejectedValueOnce(
      new ApprovalServiceError(
        "PIN terkunci. Coba lagi dalam 5 detik.",
        "MD02",
        { locked_seconds_remaining: 5 },
      ),
    );
    renderModal();
    await screen.findByLabelText("Penyetuju");
    vi.useFakeTimers();
    enterPin("468135");
    await act(async () => {
      fireEvent.click(screen.getByRole("button", { name: "Berikan Persetujuan" }));
      await Promise.resolve();
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(screen.getByText("PIN terkunci. Coba lagi dalam 5 detik.")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Angka 1" })).toBeDisabled();
    await act(async () => {
      vi.advanceTimersByTime(2000);
    });
    expect(screen.getByText("PIN terkunci. Coba lagi dalam 3 detik.")).toBeInTheDocument();
    await act(async () => {
      vi.advanceTimersByTime(3000);
    });
    expect(screen.getByRole("button", { name: "Angka 1" })).not.toBeDisabled();
  });

  it("menampilkan pesan kedaluwarsa APR03", async () => {
    const { ApprovalServiceError } = await import("../services/approvalService");
    mocks.approvalGrant.mockRejectedValueOnce(
      new ApprovalServiceError("Kedaluwarsa.", "APR03"),
    );
    renderModal();
    await screen.findByLabelText("Penyetuju");
    enterPin("468135");
    fireEvent.click(screen.getByRole("button", { name: "Berikan Persetujuan" }));
    expect(
      await screen.findByText("Persetujuan sudah kedaluwarsa. Minta persetujuan ulang."),
    ).toBeInTheDocument();
  });

  it("berhasil mengirim subjek persis, membuang PIN segera, tanpa penyimpanan", async () => {
    let resolveGrant: ((value: unknown) => void) | null = null;
    mocks.approvalGrant.mockImplementationOnce(
      () => new Promise((resolve) => {
        resolveGrant = resolve;
      }),
    );
    const setItem = vi.spyOn(Storage.prototype, "setItem");
    const { onApproved } = renderModal();
    await screen.findByLabelText("Penyetuju");
    enterPin("468135");
    fireEvent.click(screen.getByRole("button", { name: "Berikan Persetujuan" }));

    await waitFor(() => expect(mocks.approvalGrant).toHaveBeenCalledTimes(1));
    expect(mocks.approvalGrant).toHaveBeenCalledWith({
      approverUserId: "o-1",
      pin: "468135",
      action: "CASH_EXPENSE",
      subject: { op: "CASH_EXPENSE", cash_session_id: "s-1" },
      amount: "10000",
      deviceKey: "device-key-1",
    });
    // PIN sudah dibuang sebelum respons tiba.
    expect(screen.getByLabelText("0 dari 6 digit terisi")).toBeInTheDocument();
    expect(document.body.textContent).not.toContain("468135");

    await act(async () => {
      resolveGrant?.({
        approvalId: "apr-1",
        action: "CASH_EXPENSE",
        expiresAt: "2026-12-17T03:02:00Z",
        approverName: "Bu Sri",
      });
    });
    expect(onApproved).toHaveBeenCalledWith({
      approvalId: "apr-1",
      action: "CASH_EXPENSE",
      expiresAt: "2026-12-17T03:02:00Z",
      approverName: "Bu Sri",
    });
    expect(setItem).not.toHaveBeenCalled();
    setItem.mockRestore();
  });
});
