import { fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { KasPage } from "./KasPage";
import {
  CashierSessionProvider,
  useCashierSession,
} from "../components/CashierSessionContext";
import type { CashSessionDetail } from "../services/cashService";
import { md5 } from "../utils/md5";
import { formatDateTimeWIB, formatRupiah } from "../utils/formatters";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  pinStatus: vi.fn(),
  approvalApproverList: vi.fn(),
  approvalGrant: vi.fn(),
  getDeviceKey: vi.fn(() => "device-key-1"),
  cashSessionOpen: vi.fn(),
  cashSessionCurrent: vi.fn(),
  cashSessionGet: vi.fn(),
  cashSessionList: vi.fn(),
  cashExpenseRecord: vi.fn(),
  cashFloatAdd: vi.fn(),
  cashCountSubmit: vi.fn(),
  cashSessionClose: vi.fn(),
  newIdempotencyKey: vi.fn(),
  usePayloadIdempotencyKey: vi.fn(),
  _hookIndex: { value: 0 },
  from: vi.fn(),
}));

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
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
  pinStatus: mocks.pinStatus,
  approvalApproverList: mocks.approvalApproverList,
  approvalGrant: mocks.approvalGrant,
}));
vi.mock("../services/cashService", () => ({
  CashServiceError: class CashServiceError extends Error {
    code?: string;
    details?: Record<string, unknown>;
    constructor(message: string, code?: string, details?: Record<string, unknown>) {
      super(message);
      this.code = code;
      this.details = details;
    }
  },
  cashSessionOpen: mocks.cashSessionOpen,
  cashSessionCurrent: mocks.cashSessionCurrent,
  cashSessionGet: mocks.cashSessionGet,
  cashSessionList: mocks.cashSessionList,
  cashExpenseRecord: mocks.cashExpenseRecord,
  cashFloatAdd: mocks.cashFloatAdd,
  cashCountSubmit: mocks.cashCountSubmit,
  cashSessionClose: mocks.cashSessionClose,
}));
vi.mock("../services/cashierService", () => ({
  getDeviceKey: mocks.getDeviceKey,
}));
vi.mock("../lib/supabase", () => ({
  supabase: { from: mocks.from },
}));
vi.mock("../utils/idempotency", () => {
  let instance: { sig: string | null; key: string | null } | null = null;
  return {
  newIdempotencyKey: mocks.newIdempotencyKey,
  payloadSignature: (payload: unknown) => JSON.stringify(payload),
  createPayloadBoundKey: (createKey = mocks.newIdempotencyKey) => {
    let signature: string | null = null;
    let key: string | null = null;
    return {
      get: (payload: unknown) => {
        const next = JSON.stringify(payload);
        if (key === null || signature !== next) {
          signature = next;
          key = createKey();
        }
        return key;
      },
      reset: () => {
        signature = null;
        key = null;
      },
    };
  },
  usePayloadIdempotencyKey: () => {
    if (!instance) {
      instance = { sig: null, key: null };
    }
    const state = instance;
      return {
        get: (payload: unknown) => {
          const next = JSON.stringify(payload);
          if (state.key === null || state.sig !== next) {
            state.sig = next;
            state.key = mocks.newIdempotencyKey();
          }
          return state.key;
        },
        reset: () => {
          state.sig = null;
          state.key = null;
        },
      };
    },
  };
});

const OPEN_DETAIL: CashSessionDetail = {
  cashSessionId: "sess-1",
  status: "OPEN",
  openedAt: "2026-12-17T01:00:00Z",
  openedBy: "u-1",
  openedByName: "Siti",
  closedAt: null,
  closedBy: null,
  closedByName: null,
  movements: [
    {
      movementId: "m-1",
      kind: "OPENING_FLOAT",
      direction: "IN",
      amount: "100000",
      category: null,
      note: null,
      refType: null,
      refId: null,
      createdByName: "Siti",
      createdAt: "2026-12-17T01:00:00Z",
    },
    {
      movementId: "m-2",
      kind: "EXPENSE",
      direction: "OUT",
      amount: "25000",
      category: "OPERASIONAL",
      note: "Plastik",
      refType: null,
      refId: null,
      createdByName: "Siti",
      createdAt: "2026-12-17T01:30:00Z",
    },
  ],
  expectedAmount: null,
  countedAmount: null,
  difference: null,
  differenceReason: null,
};

const COUNTED_DETAIL: CashSessionDetail = {
  ...OPEN_DETAIL,
  status: "COUNTED",
  expectedAmount: "75000",
  countedAmount: "70000",
  difference: "-5000",
  differenceReason: null,
};

function SessionProbe() {
  const { active } = useCashierSession();
  return (
    <div>
      Halaman Kasir · Sesi lokal: {active ? "ADA" : "KOSONG"}
    </div>
  );
}

function renderKas(
  role: "OWNER" | "ADMIN" | "CASHIER" = "OWNER",
  session: { sessionId: string; epoch: number } | null = null,
) {
  mocks.useAuth.mockReturnValue({
    status: "authenticated",
    user: { id: "u-1", email: "u@example.test", fullName: "Pengguna", role },
  });
  return render(
    <MemoryRouter initialEntries={["/kas"]}>
      <CashierSessionProvider initialSession={session}>
        <Routes>
          <Route path="/kas" element={<KasPage />} />
          <Route path="/kasir" element={<SessionProbe />} />
        </Routes>
      </CashierSessionProvider>
    </MemoryRouter>,
  );
}

function enterPinIn(container: HTMLElement, pin: string) {
  for (const digit of pin) {
    const button = within(container).getByRole("button", { name: `Angka ${digit}` });
    fireEvent.click(button);
  }
}

function clickPinButton(pin: string) {
  for (const digit of pin) {
    fireEvent.click(screen.getByRole("button", { name: `Angka ${digit}` }));
  }
}

beforeEach(() => {
  vi.clearAllMocks();
  let keyCounter = 0;
  mocks.newIdempotencyKey.mockImplementation(() => {
    keyCounter += 1;
    return `idem-${keyCounter}`;
  });
  mocks.pinStatus.mockResolvedValue({
    hasPin: true,
    locked: false,
    lockedSecondsRemaining: 0,
    pinUpdatedAt: "2026-12-16T03:00:00Z",
  });
  mocks.approvalApproverList.mockResolvedValue([
    { userId: "o-1", fullName: "Bu Sri", role: "OWNER" },
  ]);
  mocks.approvalGrant.mockResolvedValue({
    approvalId: "apr-1",
    action: "CASH_EXPENSE",
    expiresAt: new Date(Date.now() + 120000).toISOString(),
    approverName: "Bu Sri",
  });
  mocks.cashSessionCurrent.mockResolvedValue(null);
  mocks.cashSessionList.mockResolvedValue({
    items: [],
    total: 0,
    limit: 10,
    offset: 0,
  });
  mocks.from.mockReturnValue({
    select: () => ({
      in: () =>
        Promise.resolve({
          data: [
            { key: "cash_session_open_reminder_wib", value: "03:00" },
            { key: "cash_session_close_reminder_wib", value: "14:00" },
          ],
          error: null,
        }),
    }),
  });
});

describe("KasPage - sesi kasir & buka kas", () => {
  it("kasir tanpa sesi aktif diarahkan ke halaman Kasir", async () => {
    renderKas("CASHIER", null);
    expect(
      await screen.findByText("Mulai sesi kasir di halaman Kasir terlebih dahulu."),
    ).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Ke Halaman Kasir" })).toHaveAttribute(
      "href",
      "/kasir",
    );
    expect(mocks.cashSessionCurrent).not.toHaveBeenCalled();
  });

  it("OWNER membuka kas dengan modal, PIN dibuang, dan blind count tanpa saldo/total", async () => {
    mocks.cashSessionOpen.mockResolvedValue({
      cashSessionId: "sess-1",
      status: "OPEN",
      openedAt: "2026-12-17T01:00:00Z",
      openingFloat: "50000",
      idempotencyKey: "idem-1",
    });
    mocks.cashSessionGet.mockResolvedValue(OPEN_DETAIL);
    renderKas("OWNER");

    expect(await screen.findByRole("heading", { name: "Buka Kas" })).toBeInTheDocument();
    expect(screen.getByText("Pengingat buka kas: 03.00 WIB")).toBeInTheDocument();
    fireEvent.change(screen.getByLabelText("Modal Kas Kembalian (Opsional)"), {
      target: { value: "50000" },
    });
    clickPinButton("468135");
    fireEvent.click(screen.getByRole("button", { name: "Buka Kas" }));

    await waitFor(() =>
      expect(mocks.cashSessionOpen).toHaveBeenCalledWith({
        pin: "468135",
        openingFloat: "50000",
        idempotencyKey: "idem-1",
        cashierSession: null,
      }),
    );
    expect(await screen.findByText("Ringkasan Sesi Kas")).toBeInTheDocument();
    // Blind count: tidak boleh ada saldo/selisih/harapan di DOM selama OPEN.
    expect(screen.queryByText(/Saldo/i)).not.toBeInTheDocument();
    expect(screen.queryByText(/Selisih/i)).not.toBeInTheDocument();
    expect(document.body.textContent).not.toContain("468135");
    expect(screen.getByText("Pengingat tutup kas: 14.00 WIB")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Pengeluaran Laci" })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Tambah Modal" })).toBeInTheDocument();
    expect(
      screen.getByRole("button", { name: "Hitung & Tutup Kas" }),
    ).toBeInTheDocument();
  });

  it("kasir mengirim sesi kasir perangkat saat membuka kas", async () => {
    mocks.cashSessionOpen.mockResolvedValue({
      cashSessionId: "sess-1",
      status: "OPEN",
      openedAt: "2026-12-17T01:00:00Z",
      openingFloat: "0",
      idempotencyKey: "idem-1",
    });
    mocks.cashSessionGet.mockResolvedValue(OPEN_DETAIL);
    renderKas("CASHIER", { sessionId: "cs-1", epoch: 2 });

    await screen.findByRole("heading", { name: "Buka Kas" });
    clickPinButton("468135");
    fireEvent.click(screen.getByRole("button", { name: "Buka Kas" }));
    await waitFor(() =>
      expect(mocks.cashSessionOpen).toHaveBeenCalledWith({
        pin: "468135",
        openingFloat: "0",
        idempotencyKey: "idem-1",
        cashierSession: { cashierSessionId: "cs-1", epoch: 2 },
      }),
    );
  });

  it("belum punya PIN menampilkan pesan dan tautan Atur PIN", async () => {
    mocks.pinStatus.mockResolvedValue({
      hasPin: false,
      locked: false,
      lockedSecondsRemaining: 0,
      pinUpdatedAt: null,
    });
    renderKas("OWNER");
    expect(await screen.findByText("Buat PIN terlebih dahulu.")).toBeInTheDocument();
    const link = screen.getByRole("link", { name: "Atur PIN di sini" });
    expect(link).toHaveAttribute("href", "/akun/pin");
    expect(screen.getByRole("button", { name: "Buka Kas" })).toBeDisabled();
  });

  it("CSH01 mengarahkan ke sesi yang sudah terbuka", async () => {
    mocks.cashSessionOpen.mockRejectedValueOnce(
      new (class extends Error {
        code = "CSH01";
        details = { cash_session_id: "sess-1" };
      })("Sesi kas masih terbuka."),
    );
    mocks.cashSessionCurrent
      .mockResolvedValueOnce(null)
      .mockResolvedValue({
        cashSessionId: "sess-1",
        status: "OPEN",
        openedAt: "2026-12-17T01:00:00Z",
        openedByName: "Siti",
        movementCount: 2,
      });
    mocks.cashSessionGet.mockResolvedValue(OPEN_DETAIL);
    renderKas("OWNER");
    await screen.findByRole("heading", { name: "Buka Kas" });
    clickPinButton("468135");
    fireEvent.click(screen.getByRole("button", { name: "Buka Kas" }));

    expect(await screen.findByText("Ringkasan Sesi Kas")).toBeInTheDocument();
    expect(mocks.cashSessionCurrent).toHaveBeenCalledTimes(2);
  });
});

describe("KasPage - hitung fisik & tutup", () => {
  beforeEach(() => {
    mocks.cashSessionCurrent.mockResolvedValue({
      cashSessionId: "sess-1",
      status: "OPEN",
      openedAt: "2026-12-17T01:00:00Z",
      openedByName: "Siti",
      movementCount: 2,
    });
    mocks.cashSessionGet.mockResolvedValue(OPEN_DETAIL);
  });

  it("mengunci hitungan dengan denominasi lalu menampilkan saldo sistem dan selisih", async () => {
    const countedResult = {
      cashSessionId: "sess-1",
      status: "COUNTED",
      countedAmount: "150000",
      expectedAmount: "150000",
      difference: "0",
      needsReason: false,
      countedBy: "u-1",
      countedAt: "2026-12-17T02:00:00Z",
      idempotencyKey: "idem-1",
    };
    mocks.cashCountSubmit.mockResolvedValue(countedResult);
    const countedDetail = {
      ...OPEN_DETAIL,
      status: "COUNTED",
      expectedAmount: "150000",
      countedAmount: "150000",
      difference: "0",
    };
    mocks.cashSessionGet
      .mockResolvedValueOnce(OPEN_DETAIL)
      .mockResolvedValueOnce(countedDetail);

    renderKas("OWNER");
    await screen.findByText("Ringkasan Sesi Kas");
    fireEvent.click(screen.getByRole("button", { name: "Hitung & Tutup Kas" }));
    fireEvent.change(screen.getByLabelText("Jumlah uang fisik (Rp)"), {
      target: { value: "150000" },
    });
    fireEvent.change(screen.getByLabelText("Rp100.000 (lembar/koin)"), {
      target: { value: "1" },
    });
    fireEvent.change(screen.getByLabelText("Rp50.000 (lembar/koin)"), {
      target: { value: "1" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Kunci & Kirim Hitungan" }));
    expect(await screen.findByText("Hitungan tidak bisa diubah setelah dikunci dan dikirim.")).toBeInTheDocument();
    const confirmButtons = screen.getAllByRole("button", {
      name: "Kunci & Kirim Hitungan",
    });
    fireEvent.click(confirmButtons[confirmButtons.length - 1]);

    await waitFor(() =>
      expect(mocks.cashCountSubmit).toHaveBeenCalledWith(
        expect.objectContaining({
          cashSessionId: "sess-1",
          countedAmount: "150000",
          denominations: { "100000": "1", "50000": "1" },
          cashierSession: null,
        }),
      ),
    );
    expect(await screen.findByText("Hasil Hitungan Fisik")).toBeInTheDocument();
    expect(screen.getByText("Saldo sistem")).toBeInTheDocument();
    expect(screen.getAllByText(formatRupiah("150000")).length).toBeGreaterThan(0);
    expect(screen.getByText("Hitungan fisik")).toBeInTheDocument();
  });

  it("menolak rincian denominasi yang tidak sama dengan jumlah hitungan", async () => {
    renderKas("OWNER");
    await screen.findByText("Ringkasan Sesi Kas");
    fireEvent.click(screen.getByRole("button", { name: "Hitung & Tutup Kas" }));
    fireEvent.change(screen.getByLabelText("Jumlah uang fisik (Rp)"), {
      target: { value: "100000" },
    });
    fireEvent.change(screen.getByLabelText("Rp100.000 (lembar/koin)"), {
      target: { value: "2" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Kunci & Kirim Hitungan" }));
    expect(
      await screen.findByText("Total rincian denominasi tidak sama dengan jumlah hitungan."),
    ).toBeInTheDocument();
    expect(mocks.cashCountSubmit).not.toHaveBeenCalled();
  });

  it("selisih wajib alasan, PIN tutup dibuang, dan sukses menampilkan hasil", async () => {
    mocks.cashSessionCurrent
      .mockResolvedValueOnce({
        cashSessionId: "sess-1",
        status: "COUNTED",
        openedAt: "2026-12-17T01:00:00Z",
        openedByName: "Siti",
        movementCount: 2,
      })
      .mockResolvedValue(null);
    mocks.cashSessionGet.mockResolvedValue(COUNTED_DETAIL);
    mocks.cashSessionClose.mockResolvedValue({
      cashSessionId: "sess-1",
      status: "CLOSED",
      expectedAmount: "75000",
      countedAmount: "70000",
      difference: "-5000",
      differenceReason: "Kurang receh",
      closedBy: "u-1",
      closedAt: "2026-12-17T03:00:00Z",
      idempotencyKey: "idem-1",
    });
    renderKas("OWNER");
    expect(await screen.findByText("Hasil Hitungan Fisik")).toBeInTheDocument();
    clickPinButton("468135");
    fireEvent.click(screen.getByRole("button", { name: "Tutup Kas" }));
    expect(
      await screen.findByText("Alasan selisih wajib diisi minimal 3 karakter."),
    ).toBeInTheDocument();
    expect(mocks.cashSessionClose).not.toHaveBeenCalled();

    fireEvent.change(screen.getByLabelText("Alasan selisih"), {
      target: { value: "Kurang receh" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Tutup Kas" }));
    await waitFor(() =>
      expect(mocks.cashSessionClose).toHaveBeenCalledWith({
        cashSessionId: "sess-1",
        pin: "468135",
        reason: "Kurang receh",
        idempotencyKey: "idem-1",
        cashierSession: null,
      }),
    );
    expect(
      await screen.findByText(
        `Sesi kas berhasil ditutup (${formatDateTimeWIB("2026-12-17T03:00:00Z")}).`,
      ),
    ).toBeInTheDocument();
    expect(screen.getAllByText("Kurang receh").length).toBeGreaterThan(0);
    expect(document.body.textContent).not.toContain("468135");
  });

  it("selisih 0 tidak meminta alasan", async () => {
    const noDiff: CashSessionDetail = {
      ...COUNTED_DETAIL,
      expectedAmount: "70000",
      countedAmount: "70000",
      difference: "0",
    };
    mocks.cashSessionCurrent.mockResolvedValue({
      cashSessionId: "sess-1",
      status: "COUNTED",
      openedAt: "2026-12-17T01:00:00Z",
      openedByName: "Siti",
      movementCount: 2,
    });
    mocks.cashSessionGet.mockResolvedValue(noDiff);
    mocks.cashSessionClose.mockResolvedValue({
      cashSessionId: "sess-1",
      status: "CLOSED",
      expectedAmount: "70000",
      countedAmount: "70000",
      difference: "0",
      differenceReason: null,
      closedBy: "u-1",
      closedAt: "2026-12-17T03:00:00Z",
      idempotencyKey: "idem-1",
    });
    renderKas("OWNER");
    await screen.findByText("Hasil Hitungan Fisik");
    expect(screen.queryByLabelText("Alasan selisih")).not.toBeInTheDocument();
    clickPinButton("468135");
    fireEvent.click(screen.getByRole("button", { name: "Tutup Kas" }));
    await waitFor(() =>
      expect(mocks.cashSessionClose).toHaveBeenCalledWith({
        cashSessionId: "sess-1",
        pin: "468135",
        reason: null,
        idempotencyKey: "idem-1",
        cashierSession: null,
      }),
    );
  });
});

describe("KasPage - pengeluaran & tambah modal", () => {
  beforeEach(() => {
    mocks.cashSessionCurrent.mockResolvedValue({
      cashSessionId: "sess-1",
      status: "OPEN",
      openedAt: "2026-12-17T01:00:00Z",
      openedByName: "Siti",
      movementCount: 2,
    });
    mocks.cashSessionGet.mockResolvedValue(OPEN_DETAIL);
  });

  async function openExpenseForm(amount = "10000", note = "Kertas struk") {
    await screen.findByText("Ringkasan Sesi Kas");
    fireEvent.click(screen.getByRole("button", { name: "Pengeluaran Laci" }));
    fireEvent.change(screen.getByLabelText("Jumlah (Rp)"), {
      target: { value: amount },
    });
    fireEvent.change(screen.getByLabelText("Catatan"), { target: { value: note } });
  }

  it("CSH04 menampilkan pesan server lalu memuat ulang status", async () => {
    const { CashServiceError } = await import("../services/cashService");
    mocks.cashCountSubmit.mockRejectedValueOnce(
      new CashServiceError("Hitungan sudah terkunci.", "CSH04"),
    );
    mocks.cashSessionCurrent
      .mockResolvedValueOnce({
        cashSessionId: "sess-1",
        status: "OPEN",
        openedAt: "2026-12-17T01:00:00Z",
        openedByName: "Siti",
        movementCount: 2,
      })
      .mockResolvedValue({
        cashSessionId: "sess-1",
        status: "COUNTED",
        openedAt: "2026-12-17T01:00:00Z",
        openedByName: "Siti",
        movementCount: 2,
      });
    mocks.cashSessionGet
      .mockResolvedValueOnce(OPEN_DETAIL)
      .mockResolvedValue(COUNTED_DETAIL);
    renderKas("OWNER");
    await screen.findByText("Ringkasan Sesi Kas");
    fireEvent.click(screen.getByRole("button", { name: "Hitung & Tutup Kas" }));
    fireEvent.change(screen.getByLabelText("Jumlah uang fisik (Rp)"), {
      target: { value: "150000" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Kunci & Kirim Hitungan" }));
    const confirmButtons = screen.getAllByRole("button", {
      name: "Kunci & Kirim Hitungan",
    });
    fireEvent.click(confirmButtons[confirmButtons.length - 1]);

    expect(await screen.findByText("Hitungan sudah terkunci.")).toBeInTheDocument();
    expect(await screen.findByText("Hasil Hitungan Fisik")).toBeInTheDocument();
    expect(mocks.cashSessionGet).toHaveBeenCalledTimes(2);
  });

  it("CSH05 menampilkan pesan server lalu memuat ulang status", async () => {
    const { CashServiceError } = await import("../services/cashService");
    const noDiff: CashSessionDetail = {
      ...COUNTED_DETAIL,
      expectedAmount: "70000",
      countedAmount: "70000",
      difference: "0",
    };
    mocks.cashSessionClose.mockRejectedValueOnce(
      new CashServiceError("Hitung uang fisik terlebih dahulu.", "CSH05"),
    );
    mocks.cashSessionCurrent.mockResolvedValue({
      cashSessionId: "sess-1",
      status: "COUNTED",
      openedAt: "2026-12-17T01:00:00Z",
      openedByName: "Siti",
      movementCount: 2,
    });
    mocks.cashSessionGet.mockResolvedValue(noDiff);
    renderKas("OWNER");
    await screen.findByText("Hasil Hitungan Fisik");
    clickPinButton("468135");
    fireEvent.click(screen.getByRole("button", { name: "Tutup Kas" }));
    expect(
      await screen.findByText("Hitung uang fisik terlebih dahulu."),
    ).toBeInTheDocument();
    expect(mocks.cashSessionGet).toHaveBeenCalledTimes(2);
  });

  it("OWNER mencatat pengeluaran langsung tanpa modal persetujuan", async () => {
    mocks.cashExpenseRecord.mockResolvedValue({
      movementId: "m-9",
      cashSessionId: "sess-1",
      kind: "EXPENSE",
      amount: "10000",
      category: "OPERASIONAL",
      note: "Kertas struk",
      idempotencyKey: "idem-1",
    });
    renderKas("OWNER");
    await openExpenseForm();
    fireEvent.click(screen.getByRole("button", { name: "Catat Pengeluaran" }));

    await waitFor(() =>
      expect(mocks.cashExpenseRecord).toHaveBeenCalledWith({
        cashSessionId: "sess-1",
        amount: "10000",
        category: "OPERASIONAL",
        note: "Kertas struk",
        approvalId: null,
        idempotencyKey: "idem-1",
        cashierSession: null,
      }),
    );
    expect(mocks.approvalGrant).not.toHaveBeenCalled();
    expect(screen.queryByText("Persetujuan Pengeluaran Laci")).not.toBeInTheDocument();
  });

  it("KASIR pengeluaran memicu modal dengan subjek persis dan sesi kasir", async () => {
    mocks.cashExpenseRecord.mockResolvedValue({
      movementId: "m-9",
      cashSessionId: "sess-1",
      kind: "EXPENSE",
      amount: "10000",
      category: "OPERASIONAL",
      note: "Kertas struk",
      idempotencyKey: "idem-1",
    });
    renderKas("CASHIER", { sessionId: "cs-1", epoch: 2 });
    await openExpenseForm();
    fireEvent.click(screen.getByRole("button", { name: "Minta Persetujuan & Catat" }));

    const dialog = await screen.findByRole("dialog", { name: "Persetujuan Pengeluaran Laci" });
    expect(within(dialog).getByText("Persetujuan Pengeluaran Laci")).toBeInTheDocument();
    expect(mocks.approvalGrant).not.toHaveBeenCalled();
    enterPinIn(dialog, "468135");
    fireEvent.click(within(dialog).getByRole("button", { name: "Berikan Persetujuan" }));

    await waitFor(() =>
      expect(mocks.approvalGrant).toHaveBeenCalledWith({
        approverUserId: "o-1",
        pin: "468135",
        action: "CASH_EXPENSE",
        subject: {
          op: "CASH_EXPENSE",
          cash_session_id: "sess-1",
          category: "OPERASIONAL",
          note_hash: md5("Kertas struk"),
        },
        amount: "10000",
        deviceKey: "device-key-1",
      }),
    );
    await waitFor(() =>
      expect(mocks.cashExpenseRecord).toHaveBeenCalledWith({
        cashSessionId: "sess-1",
        amount: "10000",
        category: "OPERASIONAL",
        note: "Kertas struk",
        approvalId: "apr-1",
        idempotencyKey: "idem-1",
        cashierSession: { cashierSessionId: "cs-1", epoch: 2 },
      }),
    );
  });

  it("CSH02 menampilkan pesan tanpa angka saldo", async () => {
    mocks.cashExpenseRecord.mockRejectedValueOnce(
      new (class extends Error {
        code = "CSH02";
        details = { cash_session_id: "sess-1" };
      })("Saldo kas laci tidak cukup."),
    );
    renderKas("OWNER");
    await openExpenseForm("500000");
    fireEvent.click(screen.getByRole("button", { name: "Catat Pengeluaran" }));
    expect(await screen.findByText("Saldo kas laci tidak cukup.")).toBeInTheDocument();
    expect(document.body.textContent).not.toContain("Rp75.000");
    expect(document.body.textContent).not.toContain("75000");
  });

  it("approval dipakai ulang saat gagal non-APR dan kunci idempotensi dipakai ulang", async () => {
    mocks.cashExpenseRecord
      .mockRejectedValueOnce(
        new (class extends Error {
          code = "CSH02";
          details = {};
        })("Saldo kas laci tidak cukup."),
      )
      .mockResolvedValueOnce({
        movementId: "m-9",
        cashSessionId: "sess-1",
        kind: "EXPENSE",
        amount: "10000",
        category: "OPERASIONAL",
        note: "Kertas struk",
        idempotencyKey: "idem-1",
      });
    renderKas("CASHIER", { sessionId: "cs-1", epoch: 2 });
    await openExpenseForm();
    fireEvent.click(screen.getByRole("button", { name: "Minta Persetujuan & Catat" }));
    const dialog = await screen.findByRole("dialog", { name: "Persetujuan Pengeluaran Laci" });
    enterPinIn(dialog, "468135");
    fireEvent.click(within(dialog).getByRole("button", { name: "Berikan Persetujuan" }));
    expect(await screen.findByText("Saldo kas laci tidak cukup.")).toBeInTheDocument();
    expect(mocks.cashExpenseRecord).toHaveBeenCalledTimes(1);

    fireEvent.click(screen.getByRole("button", { name: "Minta Persetujuan & Catat" }));
    await waitFor(() => expect(mocks.cashExpenseRecord).toHaveBeenCalledTimes(2));
    expect(mocks.approvalGrant).toHaveBeenCalledTimes(1);
    expect(mocks.cashExpenseRecord.mock.calls[0][0].approvalId).toBe("apr-1");
    expect(mocks.cashExpenseRecord.mock.calls[1][0].approvalId).toBe("apr-1");
    expect(mocks.cashExpenseRecord.mock.calls[0][0].idempotencyKey).toBe("idem-1");
    expect(mocks.cashExpenseRecord.mock.calls[1][0].idempotencyKey).toBe("idem-1");
  });

  it("APR03 saat dipakai meminta persetujuan ulang", async () => {
    mocks.cashExpenseRecord
      .mockRejectedValueOnce(
        new (class extends Error {
          code = "APR03";
          details = {};
        })("Persetujuan sudah kedaluwarsa."),
      )
      .mockResolvedValueOnce({
        movementId: "m-9",
        cashSessionId: "sess-1",
        kind: "EXPENSE",
        amount: "10000",
        category: "OPERASIONAL",
        note: "Kertas struk",
        idempotencyKey: "idem-1",
      });
    mocks.approvalGrant
      .mockResolvedValueOnce({
        approvalId: "apr-1",
        action: "CASH_EXPENSE",
        expiresAt: new Date(Date.now() + 120000).toISOString(),
        approverName: "Bu Sri",
      })
      .mockResolvedValueOnce({
        approvalId: "apr-2",
        action: "CASH_EXPENSE",
        expiresAt: new Date(Date.now() + 120000).toISOString(),
        approverName: "Bu Sri",
      });
    renderKas("CASHIER", { sessionId: "cs-1", epoch: 2 });
    await openExpenseForm();
    fireEvent.click(screen.getByRole("button", { name: "Minta Persetujuan & Catat" }));
    let dialog = await screen.findByRole("dialog", { name: "Persetujuan Pengeluaran Laci" });
    enterPinIn(dialog, "468135");
    fireEvent.click(within(dialog).getByRole("button", { name: "Berikan Persetujuan" }));
    await waitFor(() => expect(mocks.cashExpenseRecord).toHaveBeenCalledTimes(1));

    dialog = await screen.findByRole("dialog", { name: "Persetujuan Pengeluaran Laci" });
    expect(within(dialog).getByText("Persetujuan Pengeluaran Laci")).toBeInTheDocument();
    enterPinIn(dialog, "468135");
    fireEvent.click(within(dialog).getByRole("button", { name: "Berikan Persetujuan" }));
    await waitFor(() => expect(mocks.approvalGrant).toHaveBeenCalledTimes(2));
    await waitFor(() => expect(mocks.cashExpenseRecord).toHaveBeenCalledTimes(2));
    expect(mocks.cashExpenseRecord.mock.calls[1][0].approvalId).toBe("apr-2");
    expect(mocks.cashExpenseRecord.mock.calls[1][0].idempotencyKey).toBe("idem-2");
  });

  it("tambah modal selalu meminta persetujuan CASH_SESSION bahkan untuk OWNER", async () => {
    mocks.cashFloatAdd.mockResolvedValue({
      movementId: "m-10",
      cashSessionId: "sess-1",
      kind: "FLOAT_ADDITION",
      amount: "25000",
      idempotencyKey: "idem-1",
    });
    renderKas("OWNER");
    await screen.findByText("Ringkasan Sesi Kas");
    fireEvent.click(screen.getByRole("button", { name: "Tambah Modal" }));
    const formDialog = await screen.findByRole("dialog", { name: "Tambah Modal" });
    fireEvent.change(within(formDialog).getByLabelText("Jumlah (Rp)"), {
      target: { value: "25000" },
    });
    fireEvent.click(within(formDialog).getByRole("button", { name: "Minta Persetujuan" }));
    const approvalDialog = await screen.findByRole("dialog", { name: "Persetujuan Tambah Modal" });
    expect(within(approvalDialog).getByText("Persetujuan Tambah Modal")).toBeInTheDocument();
    enterPinIn(approvalDialog, "468135");
    fireEvent.click(within(approvalDialog).getByRole("button", { name: "Berikan Persetujuan" }));

    await waitFor(() =>
      expect(mocks.approvalGrant).toHaveBeenCalledWith({
        approverUserId: "o-1",
        pin: "468135",
        action: "CASH_SESSION",
        subject: { op: "FLOAT_ADDITION", cash_session_id: "sess-1" },
        amount: "25000",
        deviceKey: "device-key-1",
      }),
    );
    await waitFor(() =>
      expect(mocks.cashFloatAdd).toHaveBeenCalledWith(
        expect.objectContaining({
          cashSessionId: "sess-1",
          amount: "25000",
          approvalId: "apr-1",
          cashierSession: null,
        }),
      ),
    );
  });
});

describe("KasPage - riwayat sesi", () => {
  it("OWNER melihat riwayat dengan paginasi dan status tidak hanya warna", async () => {
    mocks.cashSessionList.mockResolvedValue({
      items: [
        {
          cashSessionId: "sess-old",
          status: "CLOSED",
          openedAt: "2026-12-16T01:00:00Z",
          openedByName: "Siti",
          closedAt: "2026-12-16T10:00:00Z",
          closedByName: "Siti",
          expectedAmount: "100000",
          countedAmount: "95000",
          difference: "-5000",
          differenceReason: "Kurang receh",
        },
      ],
      total: 25,
      limit: 10,
      offset: 0,
    });
    renderKas("OWNER");
    expect(await screen.findByText("Riwayat Sesi Kas")).toBeInTheDocument();
    expect((await screen.findAllByText("Ditutup")).length).toBeGreaterThan(0);
    expect(screen.getByText(formatRupiah("100000"))).toBeInTheDocument();
    expect(screen.getByText(formatRupiah("-5000"))).toBeInTheDocument();
    expect(screen.getAllByText("Kurang receh").length).toBeGreaterThan(0);
    expect(mocks.cashSessionList).toHaveBeenCalledWith({
      limit: 10,
      offset: 0,
      status: null,
    });

    fireEvent.click(screen.getByRole("button", { name: "Berikutnya" }));
    await waitFor(() =>
      expect(mocks.cashSessionList).toHaveBeenCalledWith({
        limit: 10,
        offset: 10,
        status: null,
      }),
    );
  });

  it("KASIR tidak melihat riwayat dan tidak memanggil cash_session_list", async () => {
    renderKas("CASHIER", { sessionId: "cs-1", epoch: 1 });
    await screen.findByRole("heading", { name: "Buka Kas" });
    expect(screen.queryByText("Riwayat Sesi Kas")).not.toBeInTheDocument();
    expect(mocks.cashSessionList).not.toHaveBeenCalled();
  });
});

describe("KasPage - SES02/SES03", () => {
  it.each(["SES02", "SES03"] as const)(
    "kode %s mengosongkan sesi kasir lokal dan mengarahkan ke /kasir",
    async (code) => {
      const { CashServiceError } = await import("../services/cashService");
      mocks.cashSessionOpen.mockRejectedValueOnce(
        new CashServiceError(
          code === "SES02"
            ? "Sesi kasir tidak lagi menjadi sesi aktif (fencing gagal)."
            : "Sesi kasir telah kedaluwarsa.",
          code,
        ),
      );
      renderKas("CASHIER", { sessionId: "cs-1", epoch: 2 });
      await screen.findByRole("heading", { name: "Buka Kas" });
      clickPinButton("468135");
      fireEvent.click(screen.getByRole("button", { name: "Buka Kas" }));

      expect(await screen.findByText(/Sesi lokal: KOSONG/)).toBeInTheDocument();
      expect(
        screen.queryByRole("heading", { name: "Buka Kas" }),
      ).not.toBeInTheDocument();
    },
  );
});
