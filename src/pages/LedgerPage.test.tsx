import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { LedgerPage } from "./LedgerPage";
import {
  monthStartIso,
  todayWibIso,
} from "./ledgerShared";
import type {
  AccountLedgerResult,
  AccountListResult,
  JournalListPage,
  TrialBalanceResult,
} from "../services/ledgerService";

const mocks = vi.hoisted(() => {
  class LedgerServiceError extends Error {
    code?: string;
    details?: Record<string, unknown>;
    kind: string;
    constructor(
      message: string,
      code?: string,
      details?: Record<string, unknown>,
      kind = "business",
    ) {
      super(message);
      this.name = "LedgerServiceError";
      this.code = code;
      this.details = details;
      this.kind = kind;
    }
  }
  return {
    LedgerServiceError,
    useAuth: vi.fn(),
    accountList: vi.fn(),
    journalList: vi.fn(),
    accountLedger: vi.fn(),
    trialBalance: vi.fn(),
  };
});

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/ledgerService", () => ({
  LedgerServiceError: mocks.LedgerServiceError,
  accountList: mocks.accountList,
  journalList: mocks.journalList,
  accountLedger: mocks.accountLedger,
  trialBalance: mocks.trialBalance,
}));

const TODAY = todayWibIso();
const MONTH_START = monthStartIso(TODAY);

const ACCOUNTS: AccountListResult = {
  items: [
    {
      accountId: "acc-1100",
      code: "1100",
      name: "Kas Laci",
      accountType: "ASSET",
      normalBalance: "DEBIT",
      isSystem: true,
      isActive: true,
      createdAt: "2026-12-30T10:00:00+00:00",
    },
    {
      accountId: "acc-4100",
      code: "4100",
      name: "Penjualan",
      accountType: "REVENUE",
      normalBalance: "CREDIT",
      isSystem: true,
      isActive: true,
      createdAt: "2026-12-30T10:00:00+00:00",
    },
    {
      accountId: "acc-9000",
      code: "9000",
      name: "Akun Lama",
      accountType: "EXPENSE",
      normalBalance: "DEBIT",
      isSystem: false,
      isActive: false,
      createdAt: "2026-12-30T10:00:00+00:00",
    },
  ],
  total: 3,
  includeInactive: true,
};

const JOURNAL_PAGE: JournalListPage = {
  items: [
    {
      entryId: "ent-1",
      journalNumber: "JRN-202612-000001",
      entryDate: "2026-12-31",
      postedAt: "2026-12-31T03:15:00+00:00",
      postedBy: null,
      description: "Penjualan tunai",
      sourceType: "SALE",
      sourceId: null,
      sourceEvent: "checkout",
      contentHash: "hash-1",
      lineCount: 2,
      total: "150000",
      totalDebit: "150000",
      totalCredit: "150000",
      isReversal: false,
      isReversed: true,
      reversesEntryId: null,
      reversesJournalNumber: null,
      reversedEntryId: "ent-2",
      reversalEntryId: "ent-2",
      reversalJournalNumber: "JRN-202612-000002",
    },
    {
      entryId: "ent-2",
      journalNumber: "JRN-202612-000002",
      entryDate: "2026-12-31",
      postedAt: "2026-12-31T04:15:00+00:00",
      postedBy: "u-admin",
      description: "Pembalikan penjualan tunai",
      sourceType: "REVERSAL",
      sourceId: null,
      sourceEvent: "reverse",
      contentHash: "hash-2",
      lineCount: 2,
      total: "150000",
      totalDebit: "150000",
      totalCredit: "150000",
      isReversal: true,
      isReversed: false,
      reversesEntryId: "ent-1",
      reversesJournalNumber: "JRN-202612-000001",
      reversedEntryId: null,
      reversalEntryId: null,
      reversalJournalNumber: null,
    },
  ],
  total: 2,
  limit: 50,
  offset: 0,
};

const LEDGER_RESULT: AccountLedgerResult = {
  accountId: "acc-1100",
  accountCode: "1100",
  accountName: "Kas Laci",
  accountType: "ASSET",
  normalBalance: "DEBIT",
  from: "2026-12-01",
  to: "2026-12-31",
  openingBalance: "100000",
  periodDebit: "150000",
  periodCredit: "50000",
  closingBalance: "200000",
  items: [
    {
      entryId: "ent-1",
      entryDate: "2026-12-31",
      journalNumber: "JRN-202612-000001",
      description: "Penjualan tunai",
      lineNo: 1,
      debit: "150000",
      credit: "0",
      runningBalance: "250000",
      memo: "Penerimaan tunai",
    },
  ],
  total: 1,
  limit: 50,
  offset: 0,
};

const TRIAL_UNBALANCED: TrialBalanceResult = {
  asOf: "2026-12-31",
  items: [
    {
      accountId: "acc-1100",
      accountCode: "1100",
      accountName: "Kas Laci",
      accountType: "ASSET",
      normalBalance: "DEBIT",
      totalDebit: "100000",
      totalCredit: "25000",
      balance: "75000",
    },
    {
      accountId: "acc-9000",
      accountCode: "9000",
      accountName: "Akun Kosong",
      accountType: "EXPENSE",
      normalBalance: "DEBIT",
      totalDebit: "0",
      totalCredit: "0",
      balance: "0",
    },
    {
      accountId: "acc-4100",
      accountCode: "4100",
      accountName: "Penjualan",
      accountType: "REVENUE",
      normalBalance: "CREDIT",
      totalDebit: "0",
      totalCredit: "50000",
      balance: "50000",
    },
  ],
  totalDebit: "100000",
  totalCredit: "75000",
  balanced: false,
};

const TRIAL_BALANCED: TrialBalanceResult = {
  asOf: "2026-12-31",
  items: [
    {
      accountId: "acc-1100",
      accountCode: "1100",
      accountName: "Kas Laci",
      accountType: "ASSET",
      normalBalance: "DEBIT",
      totalDebit: "75000",
      totalCredit: "0",
      balance: "75000",
    },
    {
      accountId: "acc-4100",
      accountCode: "4100",
      accountName: "Penjualan",
      accountType: "REVENUE",
      normalBalance: "CREDIT",
      totalDebit: "0",
      totalCredit: "75000",
      balance: "75000",
    },
  ],
  totalDebit: "75000",
  totalCredit: "75000",
  balanced: true,
};

function renderAt(path = "/keuangan") {
  return render(
    <MemoryRouter initialEntries={[path]}>
      <Routes>
        <Route path="/keuangan" element={<LedgerPage />} />
      </Routes>
    </MemoryRouter>,
  );
}

function expectTablesAtMostSevenColumns() {
  const tables = Array.from(document.querySelectorAll("table"));
  expect(tables.length).toBeGreaterThan(0);
  for (const table of tables) {
    expect(table.querySelectorAll("thead th").length).toBeLessThanOrEqual(7);
  }
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
  mocks.accountList.mockImplementation(async (input?: { includeInactive?: boolean }) => {
    if (input?.includeInactive) return ACCOUNTS;
    const active = ACCOUNTS.items.filter((item) => item.isActive);
    return {
      items: active,
      total: active.length,
      includeInactive: false,
    } satisfies AccountListResult;
  });
  mocks.journalList.mockResolvedValue(JOURNAL_PAGE);
  mocks.accountLedger.mockResolvedValue(LEDGER_RESULT);
  mocks.trialBalance.mockResolvedValue(TRIAL_BALANCED);
});

describe("LedgerPage hak akses", () => {
  it("kasir ditolak dan tidak memanggil layanan apa pun", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "CASHIER" } });
    renderAt("/keuangan?tab=jurnal");

    expect(
      await screen.findByText("Anda tidak memiliki akses ke data ini."),
    ).toBeInTheDocument();
    expect(
      screen.getByText(
        "Hanya Owner atau Admin yang dapat melihat data keuangan.",
      ),
    ).toBeInTheDocument();
    expect(mocks.accountList).not.toHaveBeenCalled();
    expect(mocks.journalList).not.toHaveBeenCalled();
    expect(mocks.accountLedger).not.toHaveBeenCalled();
    expect(mocks.trialBalance).not.toHaveBeenCalled();
  });

  it("OWNER dan ADMIN dapat membuka halaman Keuangan", async () => {
    for (const role of ["OWNER", "ADMIN"] as const) {
      mocks.useAuth.mockReturnValue({ user: { role } });
      const { unmount } = renderAt("/keuangan");
      expect(
        await screen.findByRole("heading", { name: "Keuangan" }),
      ).toBeInTheDocument();
      await waitFor(() => expect(mocks.journalList).toHaveBeenCalled());
      unmount();
      vi.clearAllMocks();
      mocks.useAuth.mockReturnValue({ user: { role } });
      mocks.accountList.mockResolvedValue(ACCOUNTS);
      mocks.journalList.mockResolvedValue(JOURNAL_PAGE);
    }
  });
});

describe("LedgerPage tab Jurnal", () => {
  it("menampilkan skeleton lalu tabel jurnal dengan filter default bulan berjalan", async () => {
    let resolveList!: (value: JournalListPage) => void;
    mocks.journalList.mockImplementationOnce(
      () => new Promise<JournalListPage>((resolve) => (resolveList = resolve)),
    );
    renderAt("/keuangan?tab=jurnal");

    expect(
      screen.getByRole("status", { name: "Memuat daftar jurnal" }),
    ).toBeInTheDocument();
    resolveList(JOURNAL_PAGE);

    expect(
      (await screen.findAllByRole("link", { name: "JRN-202612-000001" }))
        .length,
    ).toBeGreaterThan(0);
    expect(mocks.journalList).toHaveBeenCalledWith({
      dateFrom: MONTH_START,
      dateTo: TODAY,
      sourceType: null,
      accountCode: null,
      limit: 50,
      offset: 0,
    });
    expect(mocks.accountList).toHaveBeenCalledWith({ includeInactive: true });
    expect(screen.getAllByText("31-12-2026").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Penjualan tunai").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Sumber: Penjualan").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Sumber: Pembalikan").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Rp150.000").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Pembalik").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Dibalik").length).toBeGreaterThan(0);
    expectTablesAtMostSevenColumns();

    for (const link of screen.getAllByRole("link", { name: /Lihat/ })) {
      expect(link.getAttribute("href")).toMatch(/^\/keuangan\/jurnal\/ent-[12]$/);
    }
    const entryLinks = screen.getAllByRole("link", {
      name: "JRN-202612-000001",
    });
    for (const link of entryLinks) {
      expect(link).toHaveAttribute("href", "/keuangan/jurnal/ent-1");
    }
  });

  it("mengirim filter sumber dan akun setelah debounce tanpa meng-unmount input", async () => {
    const user = userEvent.setup();
    renderAt("/keuangan?tab=jurnal");

    await screen.findAllByRole("link", { name: "JRN-202612-000001" });
    await screen.findByRole("option", { name: "1100 — Kas Laci" });

    const sourceSelect = screen.getByLabelText("Jenis sumber");
    const accountSelect = screen.getByLabelText("Akun");
    await user.selectOptions(sourceSelect, "SALE");
    await user.selectOptions(accountSelect, "1100");

    expect(sourceSelect).toBeInTheDocument();
    expect(accountSelect).toBeInTheDocument();
    await waitFor(
      () =>
        expect(mocks.journalList).toHaveBeenLastCalledWith({
          dateFrom: MONTH_START,
          dateTo: TODAY,
          sourceType: "SALE",
          accountCode: "1100",
          limit: 50,
          offset: 0,
        }),
      { timeout: 1500 },
    );
    expect(screen.getByLabelText("Jenis sumber")).toHaveValue("SALE");
    expect(screen.getByLabelText("Akun")).toHaveValue("1100");
  });

  it("pagination 50 per halaman memanggil offset 50", async () => {
    const user = userEvent.setup();
    const page1: JournalListPage = { ...JOURNAL_PAGE, total: 51 };
    const page2: JournalListPage = {
      items: [
        {
          ...JOURNAL_PAGE.items[0],
          entryId: "ent-51",
          journalNumber: "JRN-202612-000051",
        },
      ],
      total: 51,
      limit: 50,
      offset: 50,
    };
    mocks.journalList
      .mockResolvedValueOnce(page1)
      .mockResolvedValueOnce(page2);
    renderAt("/keuangan?tab=jurnal");

    await screen.findAllByRole("link", { name: "JRN-202612-000001" });
    expect(
      screen.queryByRole("button", { name: /Sebelumnya/ }),
    ).toBeDisabled();
    await user.click(screen.getByRole("button", { name: /Selanjutnya/ }));

    await waitFor(() =>
      expect(mocks.journalList).toHaveBeenLastCalledWith(
        expect.objectContaining({ limit: 50, offset: 50 }),
      ),
    );
    expect(
      (await screen.findAllByRole("link", { name: "JRN-202612-000051" }))
        .length,
    ).toBeGreaterThan(0);
    expect(
      screen.getByText("Menampilkan 51–51 dari 51 jurnal"),
    ).toBeInTheDocument();
  });

  it("menampilkan keadaan kosong", async () => {
    mocks.journalList.mockResolvedValue({
      items: [],
      total: 0,
      limit: 50,
      offset: 0,
    });
    renderAt("/keuangan?tab=jurnal");

    expect(await screen.findByText("Belum ada jurnal")).toBeInTheDocument();
  });

  it("menampilkan galat dengan tombol Muat ulang lalu berhasil memuat ulang", async () => {
    const user = userEvent.setup();
    mocks.journalList
      .mockRejectedValueOnce(new Error("Gagal koneksi jurnal"))
      .mockResolvedValueOnce(JOURNAL_PAGE);
    renderAt("/keuangan?tab=jurnal");

    expect(
      await screen.findByText("Gagal koneksi jurnal"),
    ).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Muat ulang" }));
    expect(
      (await screen.findAllByRole("link", { name: "JRN-202612-000001" }))
        .length,
    ).toBeGreaterThan(0);
    expect(mocks.journalList).toHaveBeenCalledTimes(2);
  });

  it("AUTH2 dari server ditampilkan sebagai penolakan akses", async () => {
    mocks.journalList.mockRejectedValue(
      new mocks.LedgerServiceError(
        "AUTH2: Hanya OWNER atau ADMIN yang boleh membaca data keuangan ini.",
        "AUTH2",
      ),
    );
    renderAt("/keuangan?tab=jurnal");

    expect(
      await screen.findByText(
        "AUTH2: Hanya OWNER atau ADMIN yang boleh membaca data keuangan ini.",
      ),
    ).toBeInTheDocument();
    expect(
      screen.getByText("Anda tidak memiliki akses ke data ini."),
    ).toBeInTheDocument();
  });
});

describe("LedgerPage tab Buku Besar", () => {
  it("membaca akun dan rentang dari URL serta menampilkan ringkasan, tabel, dan tautan jurnal", async () => {
    renderAt(
      "/keuangan?tab=buku-besar&akun=1100&from=2026-12-01&to=2026-12-31",
    );

    await waitFor(() =>
      expect(mocks.accountLedger).toHaveBeenCalledWith({
        accountCode: "1100",
        dateFrom: "2026-12-01",
        dateTo: "2026-12-31",
        limit: 50,
        offset: 0,
      }),
    );
    expect(
      await screen.findByRole("heading", { name: "1100 — Kas Laci" }),
    ).toBeInTheDocument();
    expect(screen.getAllByText("Rp100.000").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Rp150.000").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Rp50.000").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Rp200.000").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Rp250.000").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Penerimaan tunai").length).toBeGreaterThan(0);
    expect(screen.getAllByText(/Saldo normal Debit/).length).toBeGreaterThan(0);
    expectTablesAtMostSevenColumns();
    const links = screen.getAllByRole("link", {
      name: "JRN-202612-000001",
    });
    expect(links.length).toBeGreaterThan(0);
    for (const link of links) {
      expect(link).toHaveAttribute("href", "/keuangan/jurnal/ent-1");
    }
  });

  it("default memilih akun pertama dan rentang awal bulan sampai hari ini", async () => {
    renderAt("/keuangan?tab=buku-besar");

    await waitFor(
      () =>
        expect(mocks.accountLedger).toHaveBeenCalledWith({
          accountCode: "1100",
          dateFrom: MONTH_START,
          dateTo: TODAY,
          limit: 50,
          offset: 0,
        }),
      { timeout: 1500 },
    );
  });

  it("tidak memanggil account_ledger bila tanggal wajib dikosongkan", async () => {
    const user = userEvent.setup();
    renderAt(
      "/keuangan?tab=buku-besar&akun=1100&from=2026-12-01&to=2026-12-31",
    );
    await waitFor(() => expect(mocks.accountLedger).toHaveBeenCalledTimes(1));

    await user.clear(screen.getByLabelText("Dari tanggal"));
    expect(
      await screen.findByText("Tanggal awal wajib diisi."),
    ).toBeInTheDocument();
    await new Promise((resolve) => window.setTimeout(resolve, 400));
    expect(mocks.accountLedger).toHaveBeenCalledTimes(1);
    expect(
      screen.getByText(
        "Tanggal awal dan tanggal akhir wajib diisi untuk membaca buku besar.",
      ),
    ).toBeInTheDocument();
  });

  it("menampilkan skeleton lalu keadaan kosong mutasi", async () => {
    let resolveLedger!: (value: AccountLedgerResult) => void;
    mocks.accountLedger.mockImplementationOnce(
      () =>
        new Promise<AccountLedgerResult>(
          (resolve) => (resolveLedger = resolve),
        ),
    );
    renderAt(
      "/keuangan?tab=buku-besar&akun=1100&from=2026-12-01&to=2026-12-31",
    );

    expect(
      screen.getByRole("status", { name: "Memuat buku besar akun" }),
    ).toBeInTheDocument();
    resolveLedger({ ...LEDGER_RESULT, items: [], total: 0 });
    expect(await screen.findByText("Belum ada mutasi")).toBeInTheDocument();
  });

  it("galat buku besar dapat dimuat ulang", async () => {
    const user = userEvent.setup();
    mocks.accountLedger
      .mockRejectedValueOnce(new Error("Server sibuk"))
      .mockResolvedValueOnce(LEDGER_RESULT);
    renderAt(
      "/keuangan?tab=buku-besar&akun=1100&from=2026-12-01&to=2026-12-31",
    );

    expect(await screen.findByText("Server sibuk")).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Muat ulang" }));
    expect(
      await screen.findByRole("heading", { name: "1100 — Kas Laci" }),
    ).toBeInTheDocument();
    expect(mocks.accountLedger).toHaveBeenCalledTimes(2);
  });
});

describe("LedgerPage tab Neraca Saldo", () => {
  it("menampilkan TIDAK SEIMBANG dengan peringatan dan menyembunyikan akun kosong secara default", async () => {
    const user = userEvent.setup();
    mocks.trialBalance.mockResolvedValue(TRIAL_UNBALANCED);
    renderAt("/keuangan?tab=neraca-saldo&as_of=2026-12-31");

    expect(
      await screen.findByText("TIDAK SEIMBANG"),
    ).toBeInTheDocument();
    expect(mocks.trialBalance).toHaveBeenCalledWith({
      asOf: "2026-12-31",
    });
    const alert = screen.getByRole("alert");
    expect(alert).toHaveTextContent("Neraca saldo tidak seimbang.");
    expect(alert).toHaveTextContent("Rp25.000");
    expect(screen.queryByText("Akun Kosong")).not.toBeInTheDocument();
    expectTablesAtMostSevenColumns();

    const toggle = screen.getByRole("switch", {
      name: "Sembunyikan akun kosong",
    });
    expect(toggle).toHaveAttribute("aria-checked", "true");
    await user.click(toggle);
    expect(toggle).toHaveAttribute("aria-checked", "false");
    expect(screen.getAllByText("Akun Kosong").length).toBeGreaterThan(0);
    const accountLinks = screen.getAllByRole("link", { name: "1100" });
    for (const link of accountLinks) {
      expect(link).toHaveAttribute("href", "/keuangan?tab=buku-besar&akun=1100");
    }
  });

  it("menampilkan Seimbang saat balanced true dan default per tanggal hari ini", async () => {
    mocks.trialBalance.mockResolvedValue(TRIAL_BALANCED);
    renderAt("/keuangan?tab=neraca-saldo");

    expect(await screen.findByText("Seimbang")).toBeInTheDocument();
    expect(mocks.trialBalance).toHaveBeenCalledWith({ asOf: TODAY });
    expect(screen.queryByText("TIDAK SEIMBANG")).not.toBeInTheDocument();
  });

  it("menampilkan skeleton lalu keadaan kosong", async () => {
    let resolveTrial!: (value: TrialBalanceResult) => void;
    mocks.trialBalance.mockImplementationOnce(
      () =>
        new Promise<TrialBalanceResult>(
          (resolve) => (resolveTrial = resolve),
        ),
    );
    renderAt("/keuangan?tab=neraca-saldo");

    expect(
      screen.getByRole("status", { name: "Memuat neraca saldo" }),
    ).toBeInTheDocument();
    resolveTrial({
      asOf: "2026-12-31",
      items: [],
      totalDebit: "0",
      totalCredit: "0",
      balanced: true,
    });
    expect(
      await screen.findByText("Tidak ada akun untuk ditampilkan"),
    ).toBeInTheDocument();
  });

  it("galat neraca saldo dapat dimuat ulang", async () => {
    const user = userEvent.setup();
    mocks.trialBalance
      .mockRejectedValueOnce(new Error("Gagal neraca"))
      .mockResolvedValueOnce(TRIAL_BALANCED);
    renderAt("/keuangan?tab=neraca-saldo");

    expect(await screen.findByText("Gagal neraca")).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Muat ulang" }));
    expect(await screen.findByText("Seimbang")).toBeInTheDocument();
    expect(mocks.trialBalance).toHaveBeenCalledTimes(2);
  });
});

describe("LedgerPage tab Daftar Akun", () => {
  it("menampilkan tabel akun aktif dan sakelar Tampilkan nonaktif memanggil ulang", async () => {
    const user = userEvent.setup();
    renderAt("/keuangan?tab=akun");

    expect(
      await screen.findByRole("heading", { name: "Daftar Akun" }),
    ).toBeInTheDocument();
    expect((await screen.findAllByText("Kas Laci")).length).toBeGreaterThan(0);
    expect(mocks.accountList).toHaveBeenCalledWith({ includeInactive: false });
    expect(screen.getAllByText("Aset").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Aktif").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Bawaan").length).toBeGreaterThan(0);
    expect(screen.queryByText("Akun Lama")).not.toBeInTheDocument();
    expectTablesAtMostSevenColumns();

    const toggle = screen.getByRole("switch", {
      name: "Tampilkan nonaktif",
    });
    expect(toggle).toHaveAttribute("aria-checked", "false");
    await user.click(toggle);
    expect(toggle).toHaveAttribute("aria-checked", "true");
    await waitFor(
      () =>
        expect(mocks.accountList).toHaveBeenLastCalledWith({
          includeInactive: true,
        }),
      { timeout: 1500 },
    );
    expect((await screen.findAllByText("Akun Lama")).length).toBeGreaterThan(0);
    expect(screen.getAllByText("Nonaktif").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Beban").length).toBeGreaterThan(0);
  });

  it("menampilkan skeleton lalu keadaan kosong", async () => {
    let resolveAccounts!: (value: AccountListResult) => void;
    mocks.accountList.mockImplementationOnce(
      () =>
        new Promise<AccountListResult>(
          (resolve) => (resolveAccounts = resolve),
        ),
    );
    renderAt("/keuangan?tab=akun");

    expect(
      screen.getByRole("status", { name: "Memuat daftar akun" }),
    ).toBeInTheDocument();
    resolveAccounts({ items: [], total: 0, includeInactive: false });
    expect(await screen.findByText("Belum ada akun")).toBeInTheDocument();
  });

  it("galat daftar akun dapat dimuat ulang", async () => {
    const user = userEvent.setup();
    mocks.accountList
      .mockRejectedValueOnce(new Error("Gagal akun"))
      .mockResolvedValueOnce(ACCOUNTS);
    renderAt("/keuangan?tab=akun");

    expect(await screen.findByText("Gagal akun")).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Muat ulang" }));
    expect((await screen.findAllByText("Kas Laci")).length).toBeGreaterThan(0);
    expect(mocks.accountList).toHaveBeenCalledTimes(2);
  });
});
