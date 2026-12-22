import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import {
  CashierSessionProvider,
  type ActiveCashierSession,
} from "../components/CashierSessionContext";
import { SaleVoidPage } from "./SaleVoidPage";
import type {
  SaleVoidPreviewResult,
  SaleVoidResult,
} from "../services/saleReturnService";

const mocks = vi.hoisted(() => {
  class SaleReturnServiceError extends Error {
    code?: string;
    details?: Record<string, unknown>;
    constructor(
      message: string,
      code?: string,
      details?: Record<string, unknown>,
    ) {
      super(message);
      this.name = "SaleReturnServiceError";
      this.code = code;
      this.details = details;
    }
  }
  return {
    SaleReturnServiceError,
    useAuth: vi.fn(),
    saleVoidPreview: vi.fn(),
    saleVoid: vi.fn(),
    approvalProps: [] as Array<{
      open: boolean;
      action: string;
      subject: unknown;
      amount: string;
    }>,
    approvalCounter: 0,
  };
});

const cashierMocks = vi.hoisted(() => ({
  validateCashierSession: vi.fn(),
  openCashierSession: vi.fn(),
  releaseCashierSession: vi.fn(),
  forceTakeoverSession: vi.fn(),
}));

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/cashierService", () => cashierMocks);
vi.mock("../services/saleReturnService", () => ({
  SaleReturnServiceError: mocks.SaleReturnServiceError,
  saleVoidPreview: mocks.saleVoidPreview,
  saleVoid: mocks.saleVoid,
}));
vi.mock("../components/ApprovalModal", () => ({
  ApprovalModal: (props: {
    open: boolean;
    action: string;
    subject: unknown;
    amount: string;
    onApproved: (grant: {
      approvalId: string;
      action: string;
      expiresAt: string;
      approverName: string;
    }) => void;
    onCancel: () => void;
  }) => {
    mocks.approvalProps.push({
      open: props.open,
      action: props.action,
      subject: props.subject,
      amount: props.amount,
    });
    if (!props.open) return null;
    return (
      <div role="dialog" aria-label="Modal Persetujuan">
        <span data-testid="approval-action">{props.action}</span>
        <span data-testid="approval-amount">{props.amount}</span>
        <span data-testid="approval-subject">
          {JSON.stringify(props.subject)}
        </span>
        <button
          type="button"
          onClick={() => {
            mocks.approvalCounter += 1;
            props.onApproved({
              approvalId: `apr-${mocks.approvalCounter}`,
              action: props.action,
              expiresAt: new Date(Date.now() + 300000).toISOString(),
              approverName: "Admin Uji",
            });
          }}
        >
          Setujui Persetujuan
        </button>
        <button type="button" onClick={props.onCancel}>
          Batalkan Persetujuan
        </button>
      </div>
    );
  },
}));

const SESSION: ActiveCashierSession = { sessionId: "cs-1", epoch: 7 };
const SESSION_PARAMS = { cashierSessionId: "cs-1", epoch: 7 };

const VOID_SUBJECT = { op: "SALE_VOID", sale_id: "sale-1" };

const PREVIEW_MANAGER: SaleVoidPreviewResult = {
  saleId: "sale-1",
  saleNumber: "SAL-202612-014",
  soldAt: "2026-12-16T02:22:00Z",
  status: "POSTED",
  totalFinal: "30500",
  cashRefund: "15500",
  nonCashRefund: { qris: "10000", transfer: "5000" },
  nonCashRefundTotal: "15000",
  creditCancelled: "0",
  cashSessionOpen: true,
  cashAvailableOk: true,
  approvalsRequired: [],
  canVoid: true,
  reason: null,
};

const PREVIEW_CASHIER: SaleVoidPreviewResult = {
  ...PREVIEW_MANAGER,
  approvalsRequired: [
    {
      action: "VOID_CORRECTION",
      subject: VOID_SUBJECT,
      amount: "30500",
    },
  ],
};

const VOID_RESULT: SaleVoidResult = {
  voidId: "void-1",
  voidNumber: "VOID-202612-003",
  saleId: "sale-1",
  saleNumber: "SAL-202612-014",
  voidedAt: "2026-12-19T07:10:00Z",
  voidedBy: "u-admin",
  reason: "Salah input",
  totalFinal: "30500",
  cashRefund: "15500",
  nonCashRefund: "15000",
  nonCashRefundQris: "10000",
  nonCashRefundTransfer: "5000",
  creditCancelled: "0",
  cashSessionId: "cs-1",
  hasApproval: false,
};

function setRole(role: "OWNER" | "ADMIN" | "CASHIER") {
  mocks.useAuth.mockReturnValue({
    status: "authenticated",
    user: {
      id: "u-1",
      email: "u@example.test",
      fullName: "Pengguna",
      role,
    },
  });
}

function renderVoid(session: ActiveCashierSession | null = SESSION) {
  return render(
    <CashierSessionProvider initialSession={session}>
      <MemoryRouter initialEntries={["/penjualan/sale-1/batal"]}>
        <Routes>
          <Route path="/penjualan/:saleId/batal" element={<SaleVoidPage />} />
          <Route path="/penjualan/:saleId" element={<div>HALAMAN DETAIL</div>} />
          <Route path="/penjualan" element={<div>HALAMAN RIWAYAT</div>} />
          <Route
            path="/penjualan/dibatalkan/:voidId"
            element={<div>HALAMAN VOID</div>}
          />
          <Route path="/kasir" element={<div>HALAMAN KASIR</div>} />
          <Route path="/kas" element={<div>HALAMAN KAS</div>} />
        </Routes>
      </MemoryRouter>
    </CashierSessionProvider>,
  );
}

async function fillReason(value = "Salah input") {
  const field = await screen.findByLabelText("Alasan pembatalan (wajib, min 3 huruf)");
  fireEvent.change(field, { target: { value } });
  fireEvent.blur(field);
}

beforeEach(() => {
  vi.resetAllMocks();
  mocks.approvalProps.length = 0;
  mocks.approvalCounter = 0;
  setRole("ADMIN");
  mocks.saleVoidPreview.mockResolvedValue(PREVIEW_MANAGER);
  mocks.saleVoid.mockResolvedValue(VOID_RESULT);
});

describe("SaleVoidPage akses & pemuatan", () => {
  it("kasir tanpa sesi perangkat melihat permintaan sesi kasir", async () => {
    setRole("CASHIER");
    renderVoid(null);
    expect(await screen.findByText("Sesi kasir belum aktif")).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "Ke Halaman Kasir" }),
    ).toHaveAttribute("href", "/kasir");
    expect(mocks.saleVoidPreview).not.toHaveBeenCalled();
  });

  it.each(["OWNER", "ADMIN"] as const)(
    "%s tanpa sesi perangkat memuat pembatalan tanpa RPC sesi kasir perangkat",
    async (role) => {
      setRole(role);
      renderVoid(null);
      expect(
        await screen.findByRole("heading", { name: /Batalkan Transaksi/ }),
      ).toBeInTheDocument();
      expect(mocks.saleVoidPreview).toHaveBeenCalledWith("sale-1", null);
      expect(cashierMocks.validateCashierSession).not.toHaveBeenCalled();
      expect(cashierMocks.openCashierSession).not.toHaveBeenCalled();
      expect(cashierMocks.releaseCashierSession).not.toHaveBeenCalled();
      expect(cashierMocks.forceTakeoverSession).not.toHaveBeenCalled();
    },
  );

  it("menampilkan rincian pratinjau dan peringatan membatalkan seluruh transaksi", async () => {
    renderVoid();
    expect(
      await screen.findByRole("heading", {
        name: /Batalkan Transaksi/,
      }),
    ).toBeInTheDocument();
    expect(mocks.saleVoidPreview).toHaveBeenCalledWith("sale-1", null);
    expect(
      await screen.findByText(
        "Membatalkan membalik SELURUH transaksi. Untuk sebagian, gunakan Retur.",
      ),
    ).toBeInTheDocument();
    expect(screen.getByText("Tunai dikembalikan dari laci")).toBeInTheDocument();
    expect(screen.getAllByText("Rp15.500").length).toBeGreaterThanOrEqual(1);
    expect(screen.getAllByText("Rp15.000").length).toBeGreaterThanOrEqual(1);
    expect(screen.getByText(/QRIS Rp10\.000/)).toBeInTheDocument();
    expect(screen.queryByText(/Saldo Laci/i)).not.toBeInTheDocument();
  });

  it("menampilkan galat muat + Coba lagi dan AUTH2 sebagai akses ditolak", async () => {
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleVoidPreview
      .mockRejectedValueOnce(
        new SaleReturnServiceError("Gagal memuat pratinjau.", "MD02"),
      )
      .mockResolvedValueOnce(PREVIEW_MANAGER);
    const first = renderVoid();
    expect(
      await screen.findByText("Gagal memuat pratinjau."),
    ).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    expect(
      await screen.findByText("Tunai dikembalikan dari laci"),
    ).toBeInTheDocument();
    first.unmount();

    mocks.saleVoidPreview.mockRejectedValue(
      new SaleReturnServiceError(
        "Kasir hanya boleh membatalkan penjualan miliknya sendiri.",
        "AUTH2",
      ),
    );
    renderVoid();
    expect(
      await screen.findByText("Anda tidak memiliki akses ke data ini."),
    ).toBeInTheDocument();
  });
});

describe("SaleVoidPage admin/pemilik", () => {
  it("mewajibkan konfirmasi kedua Ya, Batalkan sebelum memanggil sale_void", async () => {
    renderVoid();
    await fillReason();
    expect(mocks.saleVoid).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Batalkan Transaksi" }));

    const dialog = await screen.findByRole("dialog", {
      name: "Konfirmasi Pembatalan Transaksi",
    });
    expect(dialog).toBeInTheDocument();
    expect(mocks.saleVoid).not.toHaveBeenCalled();
    expect(
      screen.queryByRole("button", { name: "Minta Persetujuan" }),
    ).not.toBeInTheDocument();

    fireEvent.click(screen.getByRole("button", { name: "Ya, Batalkan" }));
    await waitFor(() => expect(mocks.saleVoid).toHaveBeenCalledTimes(1));
    const input = mocks.saleVoid.mock.calls[0][0];
    expect(input).toMatchObject({
      saleId: "sale-1",
      reason: "Salah input",
      approvalId: null,
      cashierSession: null,
    });
    expect(typeof input.idempotencyKey).toBe("string");

    expect(await screen.findByText("Transaksi Dibatalkan")).toBeInTheDocument();
    expect(screen.getByText("VOID-202612-003")).toBeInTheDocument();
    const text = document.body.textContent ?? "";
    expect(text).toContain("Pengembalian tunai Rp15.500");
    expect(text).toContain("Non-tunai Rp15.000");
    expect(text).toContain("Piutang dibatalkan Rp0");
    expect(text).not.toMatch(/Saldo Laci/i);
    expect(
      screen.getByRole("link", { name: "Lihat Detail Pembatalan" }),
    ).toHaveAttribute("href", "/penjualan/dibatalkan/void-1");
    expect(
      screen.getByRole("link", { name: "Kembali ke Detail Penjualan" }),
    ).toHaveAttribute("href", "/penjualan/sale-1");
  });

  it("tombol Kembali pada konfirmasi membatalkan tanpa memanggil layanan", async () => {
    renderVoid();
    await fillReason();
    fireEvent.click(screen.getByRole("button", { name: "Batalkan Transaksi" }));
    await screen.findByRole("dialog", {
      name: "Konfirmasi Pembatalan Transaksi",
    });
    fireEvent.click(screen.getByRole("button", { name: "Kembali" }));
    await waitFor(() =>
      expect(
        screen.queryByRole("dialog", {
          name: "Konfirmasi Pembatalan Transaksi",
        }),
      ).not.toBeInTheDocument(),
    );
    expect(mocks.saleVoid).not.toHaveBeenCalled();
  });

  it("memvalidasi alasan wajib minimal 3 karakter dan maksimal 500 karakter", async () => {
    renderVoid();
    const field = await screen.findByLabelText(
      "Alasan pembatalan (wajib, min 3 huruf)",
    );
    fireEvent.change(field, { target: { value: "ab" } });
    fireEvent.blur(field);
    expect(
      await screen.findByText(
        "Alasan pembatalan wajib diisi minimal 3 karakter dan maksimal 500 karakter.",
      ),
    ).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Batalkan Transaksi" }));
    expect(
      screen.queryByRole("dialog", {
        name: "Konfirmasi Pembatalan Transaksi",
      }),
    ).not.toBeInTheDocument();
    expect(mocks.saleVoid).not.toHaveBeenCalled();

    fireEvent.change(field, { target: { value: "x".repeat(501) } });
    fireEvent.click(screen.getByRole("button", { name: "Batalkan Transaksi" }));
    expect(mocks.saleVoid).not.toHaveBeenCalled();
  });
});

describe("SaleVoidPage kasir & persetujuan", () => {
  it("meneruskan approvals_required persis ke modal dan mengirim approval_id", async () => {
    setRole("CASHIER");
    mocks.saleVoidPreview.mockResolvedValue(PREVIEW_CASHIER);
    mocks.saleVoid.mockResolvedValue({ ...VOID_RESULT, hasApproval: true });
    renderVoid();
    await fillReason();
    expect(mocks.approvalProps).toHaveLength(0);
    fireEvent.click(screen.getByRole("button", { name: "Minta Persetujuan" }));

    expect(
      await screen.findByRole("dialog", { name: "Modal Persetujuan" }),
    ).toBeInTheDocument();
    const approval = mocks.approvalProps[mocks.approvalProps.length - 1];
    expect(approval.open).toBe(true);
    expect(approval.action).toBe("VOID_CORRECTION");
    expect(approval.amount).toBe("30500");
    expect(approval.subject).toEqual(VOID_SUBJECT);
    expect(JSON.stringify(approval.subject)).not.toContain("null");
    expect(mocks.saleVoidPreview).toHaveBeenCalledWith("sale-1", SESSION_PARAMS);

    fireEvent.click(screen.getByRole("button", { name: "Setujui Persetujuan" }));
    await waitFor(() => expect(mocks.saleVoid).toHaveBeenCalledTimes(1));
    expect(mocks.saleVoid.mock.calls[0][0]).toMatchObject({
      saleId: "sale-1",
      reason: "Salah input",
      approvalId: "apr-1",
      cashierSession: SESSION_PARAMS,
    });
    expect(await screen.findByText("Transaksi Dibatalkan")).toBeInTheDocument();
  });

  it("membuka ulang persetujuan saat APR03 dan memakai approval baru dengan kunci baru", async () => {
    setRole("CASHIER");
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleVoidPreview.mockResolvedValue(PREVIEW_CASHIER);
    mocks.saleVoid
      .mockRejectedValueOnce(
        new SaleReturnServiceError("Persetujuan sudah kedaluwarsa.", "APR03"),
      )
      .mockResolvedValueOnce(VOID_RESULT);
    renderVoid();
    await fillReason();
    fireEvent.click(screen.getByRole("button", { name: "Minta Persetujuan" }));
    fireEvent.click(
      await screen.findByRole("button", { name: "Setujui Persetujuan" }),
    );
    expect(
      await screen.findByText("Persetujuan sudah kedaluwarsa."),
    ).toBeInTheDocument();
    fireEvent.click(
      await screen.findByRole("button", { name: "Setujui Persetujuan" }),
    );
    await waitFor(() => expect(mocks.saleVoid).toHaveBeenCalledTimes(2));
    expect(mocks.saleVoid.mock.calls[0][0].approvalId).toBe("apr-1");
    expect(mocks.saleVoid.mock.calls[1][0].approvalId).toBe("apr-2");
    expect(mocks.saleVoid.mock.calls[0][0].idempotencyKey).not.toBe(
      mocks.saleVoid.mock.calls[1][0].idempotencyKey,
    );
    expect(await screen.findByText("Transaksi Dibatalkan")).toBeInTheDocument();
  });

  it("memakai kunci idempotensi sama untuk isi sama dan kunci baru untuk alasan beda", async () => {
    mocks.saleVoid
      .mockRejectedValueOnce(new Error("Jaringan putus."))
      .mockRejectedValueOnce(new Error("Jaringan putus."))
      .mockResolvedValueOnce(VOID_RESULT);
    renderVoid();
    await fillReason("Salah input");
    fireEvent.click(screen.getByRole("button", { name: "Batalkan Transaksi" }));
    fireEvent.click(await screen.findByRole("button", { name: "Ya, Batalkan" }));
    expect(await screen.findByText("Jaringan putus.")).toBeInTheDocument();

    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    await waitFor(() => expect(mocks.saleVoid).toHaveBeenCalledTimes(2));
    expect(screen.getByText("Jaringan putus.")).toBeInTheDocument();

    fireEvent.change(
      screen.getByLabelText("Alasan pembatalan (wajib, min 3 huruf)"),
      { target: { value: "Alasan berbeda" } },
    );
    fireEvent.click(screen.getByRole("button", { name: "Batalkan Transaksi" }));
    fireEvent.click(await screen.findByRole("button", { name: "Ya, Batalkan" }));
    await waitFor(() => expect(mocks.saleVoid).toHaveBeenCalledTimes(3));

    const [first, second, third] = mocks.saleVoid.mock.calls.map(
      (call) => call[0],
    );
    expect(first.idempotencyKey).toBe(second.idempotencyKey);
    expect(first.idempotencyKey).not.toBe(third.idempotencyKey);
    expect(second.reason).toBe("Salah input");
    expect(third.reason).toBe("Alasan berbeda");
    expect(await screen.findByText("Transaksi Dibatalkan")).toBeInTheDocument();
  });
});

describe("SaleVoidPage alasan tidak dapat dibatalkan (SAL02)", () => {
  it.each([
    ["ALREADY_VOIDED", "Transaksi sudah dibatalkan."],
    [
      "HAS_RETURNS",
      "Transaksi sudah pernah diretur. Gunakan retur untuk sisanya.",
    ],
    [
      "RECEIVABLE_PAID",
      "Piutang transaksi ini sudah dibayar sebagian. Gunakan retur.",
    ],
    [
      "NOT_SAME_DAY",
      "Pembatalan hanya bisa di hari yang sama dengan penjualan.",
    ],
  ])("menonaktifkan tombol dan menjelaskan reason %s", async (reason, message) => {
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleVoidPreview.mockRejectedValue(
      new SaleReturnServiceError(message, "SAL02", { reason }),
    );
    renderVoid();
    expect(await screen.findByText(message)).toBeInTheDocument();
    const button = screen.getByRole("button", { name: "Batalkan Transaksi" });
    expect(button).toBeDisabled();
    expect(mocks.saleVoid).not.toHaveBeenCalled();
    expect(
      screen.queryByLabelText("Alasan pembatalan (wajib, min 3 huruf)"),
    ).not.toBeInTheDocument();
  });

  it("menampilkan SAL02 saat menyimpan dan menonaktifkan tombol", async () => {
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleVoid.mockRejectedValue(
      new SaleReturnServiceError("Transaksi sudah dibatalkan.", "SAL02", {
        reason: "ALREADY_VOIDED",
      }),
    );
    renderVoid();
    await fillReason();
    fireEvent.click(screen.getByRole("button", { name: "Batalkan Transaksi" }));
    fireEvent.click(await screen.findByRole("button", { name: "Ya, Batalkan" }));
    expect(
      await screen.findByText("Transaksi sudah dibatalkan."),
    ).toBeInTheDocument();
    expect(
      screen.getByRole("button", { name: "Batalkan Transaksi" }),
    ).toBeDisabled();
  });
});

describe("SaleVoidPage kas laci", () => {
  it("menampilkan CSH03 + Buka Kas hanya bila tunai dikembalikan > 0", async () => {
    mocks.saleVoidPreview.mockResolvedValue({
      ...PREVIEW_MANAGER,
      canVoid: false,
      reason: "CSH03",
      cashSessionOpen: false,
    });
    const first = renderVoid();
    expect(
      await screen.findByText("Buka kas terlebih dahulu."),
    ).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Buka Kas" })).toHaveAttribute(
      "href",
      "/kas",
    );
    expect(
      screen.getByRole("button", { name: "Batalkan Transaksi" }),
    ).toBeDisabled();
    first.unmount();

    mocks.saleVoidPreview.mockResolvedValue({
      ...PREVIEW_MANAGER,
      cashRefund: "0",
      cashSessionOpen: false,
      cashAvailableOk: false,
      canVoid: false,
      reason: "CSH03",
    });
    renderVoid();
    expect(
      await screen.findByText("Tunai dikembalikan dari laci"),
    ).toBeInTheDocument();
    expect(screen.getAllByText("Rp0").length).toBeGreaterThanOrEqual(1);
    expect(
      screen.queryByText("Buka kas terlebih dahulu."),
    ).not.toBeInTheDocument();
    expect(screen.queryByRole("link", { name: "Buka Kas" })).not.toBeInTheDocument();
  });

  it("menampilkan CSH02 tanpa Buka Kas hanya bila tunai > 0", async () => {
    mocks.saleVoidPreview.mockResolvedValueOnce({
      ...PREVIEW_MANAGER,
      canVoid: false,
      reason: "CSH02",
      cashAvailableOk: false,
    });
    const first = renderVoid();
    expect(
      await screen.findByText("Saldo kas laci tidak cukup."),
    ).toBeInTheDocument();
    expect(screen.queryByRole("link", { name: "Buka Kas" })).not.toBeInTheDocument();
    expect(
      screen.getByRole("button", { name: "Batalkan Transaksi" }),
    ).toBeDisabled();
    first.unmount();

    mocks.saleVoidPreview.mockResolvedValue({
      ...PREVIEW_MANAGER,
      cashRefund: "0",
      nonCashRefund: { qris: "0", transfer: "30500" },
      nonCashRefundTotal: "30500",
      cashAvailableOk: false,
      canVoid: true,
      reason: null,
    });
    renderVoid();
    await fillReason();
    expect(
      screen.queryByText("Saldo kas laci tidak cukup."),
    ).not.toBeInTheDocument();
    expect(
      screen.getByRole("button", { name: "Batalkan Transaksi" }),
    ).not.toBeDisabled();
  });

  it("menampilkan CSH03/CSH02 saat menyimpan, dengan Buka Kas atau Coba lagi", async () => {
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleVoid.mockRejectedValueOnce(
      new SaleReturnServiceError("Buka kas terlebih dahulu.", "CSH03"),
    );
    const first = renderVoid();
    await fillReason();
    fireEvent.click(screen.getByRole("button", { name: "Batalkan Transaksi" }));
    fireEvent.click(await screen.findByRole("button", { name: "Ya, Batalkan" }));
    expect(
      await screen.findByRole("link", { name: "Buka Kas" }),
    ).toHaveAttribute("href", "/kas");
    expect(
      screen.queryByRole("button", { name: "Coba lagi" }),
    ).not.toBeInTheDocument();
    first.unmount();

    mocks.saleVoid.mockReset();
    mocks.saleVoid
      .mockRejectedValueOnce(
        new SaleReturnServiceError("Saldo kas laci tidak cukup.", "CSH02"),
      )
      .mockResolvedValueOnce(VOID_RESULT);
    renderVoid();
    await fillReason();
    fireEvent.click(screen.getByRole("button", { name: "Batalkan Transaksi" }));
    fireEvent.click(await screen.findByRole("button", { name: "Ya, Batalkan" }));
    expect(
      await screen.findByText("Saldo kas laci tidak cukup."),
    ).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    expect(await screen.findByText("Transaksi Dibatalkan")).toBeInTheDocument();
  });
});

describe("SaleVoidPage sesi & galat lain", () => {
  it("mengosongkan sesi dan mengarahkan ke /kasir saat SES02/SES03", async () => {
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleVoidPreview.mockRejectedValue(
      new SaleReturnServiceError(
        "Sesi kasir tidak lagi aktif. Silakan mulai sesi kasir kembali.",
        "SES02",
      ),
    );
    const first = renderVoid();
    expect(await screen.findByText("HALAMAN KASIR")).toBeInTheDocument();
    first.unmount();

    mocks.saleVoidPreview.mockResolvedValue(PREVIEW_MANAGER);
    mocks.saleVoid.mockRejectedValue(
      new SaleReturnServiceError(
        "Sesi kasir telah kedaluwarsa. Silakan mulai sesi kasir kembali.",
        "SES03",
      ),
    );
    renderVoid();
    await fillReason();
    fireEvent.click(screen.getByRole("button", { name: "Batalkan Transaksi" }));
    fireEvent.click(await screen.findByRole("button", { name: "Ya, Batalkan" }));
    expect(await screen.findByText("HALAMAN KASIR")).toBeInTheDocument();
  });

  it("menampilkan galat IDE01 dan AUTH2 saat menyimpan tanpa retry otomatis", async () => {
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleVoid.mockRejectedValueOnce(
      new SaleReturnServiceError(
        "Kunci idempotensi sudah dipakai untuk permintaan berbeda. Muat ulang halaman lalu coba lagi.",
        "IDE01",
      ),
    );
    const first = renderVoid();
    await fillReason();
    fireEvent.click(screen.getByRole("button", { name: "Batalkan Transaksi" }));
    fireEvent.click(await screen.findByRole("button", { name: "Ya, Batalkan" }));
    expect(
      await screen.findByText(
        "Kunci idempotensi sudah dipakai untuk permintaan berbeda. Muat ulang halaman lalu coba lagi.",
      ),
    ).toBeInTheDocument();
    expect(
      screen.queryByRole("button", { name: "Coba lagi" }),
    ).not.toBeInTheDocument();
    first.unmount();

    mocks.saleVoid.mockReset();
    mocks.saleVoid.mockRejectedValue(
      new SaleReturnServiceError(
        "Kasir hanya boleh membatalkan penjualan miliknya sendiri.",
        "AUTH2",
      ),
    );
    renderVoid();
    await fillReason();
    fireEvent.click(screen.getByRole("button", { name: "Batalkan Transaksi" }));
    fireEvent.click(await screen.findByRole("button", { name: "Ya, Batalkan" }));
    expect(
      await screen.findByText(
        "Kasir hanya boleh membatalkan penjualan miliknya sendiri.",
      ),
    ).toBeInTheDocument();
    expect(
      screen.queryByRole("button", { name: "Coba lagi" }),
    ).not.toBeInTheDocument();
  });
});
