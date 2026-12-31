import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("../lib/supabase", () => ({ supabase: { rpc: mocks.rpc } }));

import {
  LedgerServiceError,
  accountLedger,
  accountList,
  describeLedgerError,
  journalGet,
  journalList,
  trialBalance,
} from "./ledgerService";

const OK = (data: unknown) => ({ data: { ok: true, data }, error: null });
const OK_RAW = (jsonText: string) => ({
  data: { ok: true, data: JSON.parse(jsonText) as unknown },
  error: null,
});
const FAIL = (
  code: string,
  message: string,
  details?: Record<string, unknown>,
) => ({
  data: { ok: false, error: { code, message, ...(details ?? {}) } },
  error: null,
});

function hasNullDeep(value: unknown): boolean {
  if (value === null) return true;
  if (Array.isArray(value)) return value.some(hasNullDeep);
  if (typeof value === "object" && value !== null) {
    return Object.values(value as Record<string, unknown>).some(hasNullDeep);
  }
  return false;
}

/** `null` hanya boleh berada di level atas parameter RPC. */
function expectNoNestedNull(args: Record<string, unknown>) {
  for (const value of Object.values(args)) {
    if (value !== null && typeof value === "object") {
      expect(hasNullDeep(value)).toBe(false);
    }
  }
}

const RAW_ACCOUNTS = `{
  "items": [
    {
      "account_id": "acc-1100",
      "code": "1100",
      "name": "Kas Laci",
      "account_type": "ASSET",
      "normal_balance": "DEBIT",
      "is_system": true,
      "is_active": true,
      "created_at": "2026-12-30T10:00:00+00:00"
    },
    {
      "account_id": "acc-9000",
      "code": "9000",
      "name": "Akun Lama",
      "account_type": "EXPENSE",
      "normal_balance": "DEBIT",
      "is_system": false,
      "is_active": false,
      "created_at": "2026-12-30T11:00:00+00:00"
    }
  ],
  "total": 2,
  "include_inactive": true
}`;

const RAW_JOURNAL_LIST = `{
  "items": [
    {
      "entry_id": "ent-1",
      "journal_number": "JRN-202612-000001",
      "entry_date": "2026-12-31",
      "posted_at": "2026-12-31T03:15:00+00:00",
      "description": "Penjualan tunai",
      "source_type": "SALE",
      "source_id": null,
      "source_event": "checkout",
      "reverses_entry_id": null,
      "posted_by": null,
      "content_hash": "abc123",
      "total_debit": 150000,
      "total_credit": 150000,
      "total": 150000,
      "line_count": 2,
      "is_reversed": false,
      "is_reversal": false,
      "reversal_entry_id": null,
      "reversal_journal_number": null,
      "reversed_entry_id": null,
      "reverses_journal_number": null
    }
  ],
  "total": 1,
  "limit": 50,
  "offset": 0
}`;

/** Fixture keluaran asli `journal_get`: baris tanpa `memo` dihilangkan server. */
const RAW_JOURNAL_GET = `{
  "entry_id": "ent-1",
  "journal_number": "JRN-202612-000001",
  "entry_date": "2026-12-31",
  "posted_at": "2026-12-31T03:15:00+00:00",
  "description": "Penjualan tunai",
  "source_type": "SALE",
  "source_id": null,
  "source_event": "checkout",
  "reverses_entry_id": null,
  "posted_by": "u-admin",
  "content_hash": "abc123",
  "total_debit": 150000,
  "total_credit": 150000,
  "total": 150000,
  "line_count": 2,
  "is_reversed": false,
  "is_reversal": false,
  "reversal_entry_id": null,
  "reversal_journal_number": null,
  "reversed_entry_id": null,
  "reverses_journal_number": null,
  "lines": [
    {
      "line_id": "ln-1",
      "line_no": 1,
      "account_id": "acc-1100",
      "account_code": "1100",
      "account_name": "Kas Laci",
      "debit": 150000,
      "credit": 0,
      "memo": "Penerimaan tunai"
    },
    {
      "line_id": "ln-2",
      "line_no": 2,
      "account_id": "acc-4100",
      "account_code": "4100",
      "account_name": "Penjualan",
      "debit": 0,
      "credit": 150000
    }
  ]
}`;

/** Halaman 2 tetap membawa saldo berjalan & saldo akhir utuh dari server. */
const RAW_LEDGER = `{
  "account_id": "acc-1200",
  "account_code": "1200",
  "account_name": "Persediaan Barang Dagang",
  "account_type": "ASSET",
  "normal_balance": "DEBIT",
  "from": "2026-12-01",
  "to": "2026-12-31",
  "opening_balance": 500000,
  "closing_balance": 725000,
  "period_debit": 300000,
  "period_credit": 75000,
  "total": 4,
  "limit": 2,
  "offset": 2,
  "items": [
    {
      "entry_id": "ent-2",
      "journal_number": "JRN-202612-000002",
      "entry_date": "2026-12-20",
      "description": "Pembelian barang",
      "line_no": 1,
      "debit": 300000,
      "credit": 0,
      "running_balance": 800000,
      "memo": "Batch A"
    },
    {
      "entry_id": "ent-3",
      "journal_number": "JRN-202612-000003",
      "entry_date": "2026-12-21",
      "description": "Harga pokok penjualan",
      "line_no": 2,
      "debit": 0,
      "credit": 75000,
      "running_balance": 725000
    }
  ]
}`;

const RAW_TRIAL_BALANCE = `{
  "as_of": "2026-12-31",
  "items": [
    {
      "account_id": "acc-1100",
      "account_code": "1100",
      "account_name": "Kas Laci",
      "account_type": "ASSET",
      "normal_balance": "DEBIT",
      "total_debit": 100000,
      "total_credit": 25000,
      "balance": 75000
    },
    {
      "account_id": "acc-4100",
      "account_code": "4100",
      "account_name": "Penjualan",
      "account_type": "REVENUE",
      "normal_balance": "CREDIT",
      "total_debit": 0,
      "total_credit": 50000,
      "balance": 50000
    }
  ],
  "total_debit": 100000,
  "total_credit": 75000,
  "balanced": false
}`;

beforeEach(() => {
  vi.clearAllMocks();
});

describe("ledgerService.accountList", () => {
  it("mengirim p_include_inactive dan mengurai keluaran asli account_list", async () => {
    mocks.rpc.mockResolvedValueOnce(OK_RAW(RAW_ACCOUNTS));

    const result = await accountList({ includeInactive: true });

    expect(mocks.rpc).toHaveBeenCalledWith("account_list", {
      p_include_inactive: true,
    });
    expect(result.includeInactive).toBe(true);
    expect(result.total).toBe(2);
    expect(result.items[0]).toEqual({
      accountId: "acc-1100",
      code: "1100",
      name: "Kas Laci",
      accountType: "ASSET",
      normalBalance: "DEBIT",
      isSystem: true,
      isActive: true,
      createdAt: "2026-12-30T10:00:00+00:00",
    });
    expect(result.items[1].isActive).toBe(false);
  });

  it("default mengirim p_include_inactive false", async () => {
    mocks.rpc.mockResolvedValueOnce(OK_RAW(RAW_ACCOUNTS));
    await accountList();
    expect(mocks.rpc).toHaveBeenCalledWith("account_list", {
      p_include_inactive: false,
    });
  });
});

describe("ledgerService.journalList", () => {
  it("mengirim filter opsional null hanya di level atas dan menormalkan uang", async () => {
    mocks.rpc.mockResolvedValueOnce(OK_RAW(RAW_JOURNAL_LIST));

    const result = await journalList({});

    const args = mocks.rpc.mock.calls[0][1] as Record<string, unknown>;
    expect(mocks.rpc).toHaveBeenCalledWith("journal_list", {
      p_from: null,
      p_to: null,
      p_source_type: null,
      p_account_code: null,
      p_limit: 50,
      p_offset: 0,
    });
    expectNoNestedNull(args);
    expect(result.items[0]).toMatchObject({
      entryId: "ent-1",
      journalNumber: "JRN-202612-000001",
      entryDate: "2026-12-31",
      postedAt: "2026-12-31T03:15:00+00:00",
      postedBy: null,
      sourceType: "SALE",
      sourceId: null,
      contentHash: "abc123",
      lineCount: 2,
      total: "150000",
      totalDebit: "150000",
      totalCredit: "150000",
      isReversal: false,
      isReversed: false,
      reversesEntryId: null,
      reversesJournalNumber: null,
      reversedEntryId: null,
      reversalEntryId: null,
      reversalJournalNumber: null,
    });
    expect(result).toMatchObject({ total: 1, limit: 50, offset: 0 });
  });

  it("meneruskan semua filter dan pagination apa adanya", async () => {
    mocks.rpc.mockResolvedValueOnce(OK_RAW(RAW_JOURNAL_LIST));

    await journalList({
      dateFrom: "2026-12-01",
      dateTo: "2026-12-31",
      sourceType: "SALE",
      accountCode: "1100",
      limit: 25,
      offset: 25,
    });

    expect(mocks.rpc).toHaveBeenCalledWith("journal_list", {
      p_from: "2026-12-01",
      p_to: "2026-12-31",
      p_source_type: "SALE",
      p_account_code: "1100",
      p_limit: 25,
      p_offset: 25,
    });
  });

  it("mengubah string uang kanonik dari server menjadi teks bilangan bulat", async () => {
    mocks.rpc.mockResolvedValueOnce(
      OK({
        items: [
          {
            ...JSON.parse(RAW_JOURNAL_LIST).items[0],
            total: "0150000",
            total_debit: "150000",
            total_credit: 150000,
          },
        ],
        total: 1,
        limit: 50,
        offset: 0,
      }),
    );

    const result = await journalList();
    expect(result.items[0].total).toBe("150000");
    expect(result.items[0].totalDebit).toBe("150000");
    expect(result.items[0].totalCredit).toBe("150000");
  });
});

describe("ledgerService.journalGet", () => {
  it("mengurai baris jurnal dan menerima memo yang hilang", async () => {
    mocks.rpc.mockResolvedValueOnce(OK_RAW(RAW_JOURNAL_GET));

    const result = await journalGet("ent-1");

    expect(mocks.rpc).toHaveBeenCalledWith("journal_get", {
      p_entry_id: "ent-1",
    });
    expect(result.entryId).toBe("ent-1");
    expect(result.postedBy).toBe("u-admin");
    expect(result.totalDebit).toBe("150000");
    expect(result.totalCredit).toBe("150000");
    expect(result.lines).toHaveLength(2);
    expect(result.lines[0]).toMatchObject({
      lineId: "ln-1",
      lineNo: 1,
      accountCode: "1100",
      accountName: "Kas Laci",
      debit: "150000",
      credit: "0",
      memo: "Penerimaan tunai",
    });
    expect(result.lines[1].memo).toBeNull();
  });

  it("menerima memo null dari hasil pembalikan dan posted_by null", async () => {
    const raw = JSON.parse(RAW_JOURNAL_GET) as Record<string, unknown>;
    raw.posted_by = null;
    raw.lines = [
      {
        line_id: "ln-r1",
        line_no: 1,
        account_id: "acc-1100",
        account_code: "1100",
        account_name: "Kas Laci",
        debit: 0,
        credit: 150000,
        memo: null,
      },
    ];
    mocks.rpc.mockResolvedValueOnce(OK(raw));

    const result = await journalGet("ent-1");
    expect(result.postedBy).toBeNull();
    expect(result.lines[0].memo).toBeNull();
  });
});

describe("ledgerService.accountLedger", () => {
  it("selalu mengirim p_from dan p_to serta mempertahankan saldo halaman 2", async () => {
    mocks.rpc.mockResolvedValueOnce(OK_RAW(RAW_LEDGER));

    const result = await accountLedger({
      accountCode: "1200",
      dateFrom: "2026-12-01",
      dateTo: "2026-12-31",
      limit: 2,
      offset: 2,
    });

    const args = mocks.rpc.mock.calls[0][1] as Record<string, unknown>;
    expect(mocks.rpc).toHaveBeenCalledWith("account_ledger", {
      p_account_code: "1200",
      p_from: "2026-12-01",
      p_to: "2026-12-31",
      p_limit: 2,
      p_offset: 2,
    });
    expectNoNestedNull(args);
    expect(result).toMatchObject({
      accountId: "acc-1200",
      accountCode: "1200",
      accountName: "Persediaan Barang Dagang",
      accountType: "ASSET",
      normalBalance: "DEBIT",
      from: "2026-12-01",
      to: "2026-12-31",
      openingBalance: "500000",
      closingBalance: "725000",
      periodDebit: "300000",
      periodCredit: "75000",
      total: 4,
      limit: 2,
      offset: 2,
    });
    expect(result.items).toHaveLength(2);
    expect(result.items[0]).toMatchObject({
      entryId: "ent-2",
      journalNumber: "JRN-202612-000002",
      runningBalance: "800000",
      memo: "Batch A",
    });
    expect(result.items[1].runningBalance).toBe("725000");
    expect(result.items[1].memo).toBeNull();
  });

  it("mengirim default limit 50/offset 0 dan tetap mewajibkan dua tanggal", async () => {
    mocks.rpc.mockResolvedValueOnce(OK_RAW(RAW_LEDGER));

    await accountLedger({
      accountCode: "1200",
      dateFrom: "2026-12-01",
      dateTo: "2026-12-31",
    });

    expect(mocks.rpc).toHaveBeenCalledWith("account_ledger", {
      p_account_code: "1200",
      p_from: "2026-12-01",
      p_to: "2026-12-31",
      p_limit: 50,
      p_offset: 0,
    });
  });
});

describe("ledgerService.trialBalance", () => {
  it("mengirim p_as_of null secara default dan mengurai balanced false", async () => {
    mocks.rpc.mockResolvedValueOnce(OK_RAW(RAW_TRIAL_BALANCE));

    const result = await trialBalance();

    expect(mocks.rpc).toHaveBeenCalledWith("trial_balance", {
      p_as_of: null,
    });
    expect(result).toMatchObject({
      asOf: "2026-12-31",
      totalDebit: "100000",
      totalCredit: "75000",
      balanced: false,
    });
    expect(result.items[0]).toMatchObject({
      accountCode: "1100",
      accountName: "Kas Laci",
      accountType: "ASSET",
      normalBalance: "DEBIT",
      totalDebit: "100000",
      totalCredit: "25000",
      balance: "75000",
    });
    expect(result.items[1].balance).toBe("50000");
  });

  it("meneruskan p_as_of tanggal yang diminta", async () => {
    mocks.rpc.mockResolvedValueOnce(OK_RAW(RAW_TRIAL_BALANCE));
    await trialBalance({ asOf: "2026-12-15" });
    expect(mocks.rpc).toHaveBeenCalledWith("trial_balance", {
      p_as_of: "2026-12-15",
    });
  });
});

describe("ledgerService galat", () => {
  it("menampilkan {ok:false} sebagai KODE: pesan server apa adanya", async () => {
    mocks.rpc.mockResolvedValueOnce(
      FAIL("AUTH2", "Hanya OWNER atau ADMIN yang boleh membaca data keuangan ini."),
    );

    await expect(journalList()).rejects.toMatchObject({
      name: "LedgerServiceError",
      kind: "business",
      code: "AUTH2",
      message:
        "AUTH2: Hanya OWNER atau ADMIN yang boleh membaca data keuangan ini.",
    });
  });

  it("mempertahankan pesan MD02 server untuk account_ledger tanpa tanggal", async () => {
    mocks.rpc.mockResolvedValueOnce(FAIL("MD02", "p_from dan p_to wajib diisi."));

    await expect(
      accountLedger({ accountCode: "1100", dateFrom: "", dateTo: "" }),
    ).rejects.toMatchObject({
      kind: "business",
      code: "MD02",
      message: "MD02: p_from dan p_to wajib diisi.",
    });
  });

  it("membedakan galat jaringan, PostgREST, dan format respons", async () => {
    mocks.rpc.mockRejectedValueOnce(new Error("Failed to fetch"));
    await expect(accountList()).rejects.toMatchObject({
      kind: "network",
      message: expect.stringContaining("Tidak dapat terhubung ke server"),
    });

    mocks.rpc.mockResolvedValueOnce({
      data: null,
      error: { code: "PGRST202", message: "Function not found" },
    });
    await expect(accountList()).rejects.toMatchObject({
      kind: "server",
      code: "PGRST202",
      message: "Galat server (account_list): PGRST202: Function not found",
    });

    mocks.rpc.mockResolvedValueOnce({ data: "bukan objek", error: null });
    await expect(accountList()).rejects.toMatchObject({
      kind: "parse",
      message: expect.stringContaining("Format respons RPC tidak valid"),
    });

    mocks.rpc.mockResolvedValueOnce(OK({ items: [], total: 0 }));
    await expect(accountList()).rejects.toMatchObject({
      kind: "parse",
      message: expect.stringContaining("include_inactive"),
    });
  });

  it("describeLedgerError memakai pesan cadangan hanya bila pesan server kosong", () => {
    expect(describeLedgerError("MD03", "Akun tidak ditemukan.")).toBe(
      "MD03: Akun tidak ditemukan.",
    );
    expect(describeLedgerError("MD03", "  ")).toBe("MD03: Data tidak ditemukan.");
    expect(describeLedgerError(undefined, "Pesan polos")).toBe("Pesan polos");
    expect(new LedgerServiceError("x")).toBeInstanceOf(Error);
  });
});
