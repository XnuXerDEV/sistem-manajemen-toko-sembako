import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { JournalDetailPage } from "./JournalDetailPage";
import { formatDateTimeWIB } from "../utils/formatters";
import type { JournalDetail } from "../services/ledgerService";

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
    journalGet: vi.fn(),
  };
});

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/ledgerService", () => ({
  LedgerServiceError: mocks.LedgerServiceError,
  journalGet: mocks.journalGet,
}));

const DETAIL: JournalDetail = {
  entryId: "ent-1",
  journalNumber: "JRN-202612-000001",
  entryDate: "2026-12-31",
  postedAt: "2026-12-31T03:15:00+00:00",
  postedBy: "u-admin",
  description: "Penjualan tunai",
  sourceType: "SALE",
  sourceId: "sale-1",
  sourceEvent: "checkout",
  contentHash: "hash-1",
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
  lines: [
    {
      lineId: "ln-1",
      lineNo: 1,
      accountId: "acc-1100",
      accountCode: "1100",
      accountName: "Kas Laci",
      debit: "150000",
      credit: "0",
      memo: "Penerimaan tunai",
    },
    {
      lineId: "ln-2",
      lineNo: 2,
      accountId: "acc-4100",
      accountCode: "4100",
      accountName: "Penjualan",
      debit: "0",
      credit: "150000",
      memo: null,
    },
  ],
};

function renderAt(path = "/keuangan/jurnal/ent-1") {
  return render(
    <MemoryRouter initialEntries={[path]}>
      <Routes>
        <Route
          path="/keuangan/jurnal/:entryId"
          element={<JournalDetailPage />}
        />
      </Routes>
    </MemoryRouter>,
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
  mocks.journalGet.mockResolvedValue(DETAIL);
});

describe("JournalDetailPage", () => {
  it("OWNER dapat membaca detail jurnal seimbang beserta baris dan tautan akun", async () => {
    renderAt();

    expect(
      await screen.findByRole("heading", { name: "Detail Jurnal" }),
    ).toBeInTheDocument();
    expect(mocks.journalGet).toHaveBeenCalledWith("ent-1");
    expect(screen.getByText("JRN-202612-000001")).toBeInTheDocument();
    expect(screen.getAllByText("31-12-2026").length).toBeGreaterThan(0);
    expect(
      screen.getAllByText(formatDateTimeWIB(DETAIL.postedAt)).length,
    ).toBeGreaterThan(0);
    expect(screen.getAllByText("Penjualan").length).toBeGreaterThan(0);
    expect(screen.getByText("Penjualan tunai")).toBeInTheDocument();
    expect(screen.getAllByText("Kas Laci").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Penerimaan tunai").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Rp150.000").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Seimbang").length).toBeGreaterThan(0);
    expect(screen.queryByText("Tidak seimbang")).not.toBeInTheDocument();
    expect(screen.getAllByText("-").length).toBeGreaterThan(0);

    const tables = Array.from(document.querySelectorAll("table"));
    expect(tables.length).toBeGreaterThan(0);
    for (const table of tables) {
      expect(table.querySelectorAll("thead th").length).toBeLessThanOrEqual(7);
    }

    const accountLinks = screen.getAllByRole("link", { name: "1100" });
    expect(accountLinks.length).toBeGreaterThan(0);
    for (const link of accountLinks) {
      expect(link).toHaveAttribute(
        "href",
        "/keuangan?tab=buku-besar&akun=1100",
      );
    }
  });

  it("ADMIN dapat membaca detail jurnal", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
    renderAt();

    expect(
      await screen.findByRole("heading", { name: "Detail Jurnal" }),
    ).toBeInTheDocument();
    expect(mocks.journalGet).toHaveBeenCalledWith("ent-1");
  });

  it("kasir ditolak tanpa memanggil layanan", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "CASHIER" } });
    renderAt();

    expect(
      await screen.findByText("Anda tidak memiliki akses ke data ini."),
    ).toBeInTheDocument();
    expect(
      screen.getByText(
        "Hanya Owner atau Admin yang dapat melihat data keuangan.",
      ),
    ).toBeInTheDocument();
    expect(mocks.journalGet).not.toHaveBeenCalled();
  });

  it("menampilkan status Pembalik dan tautan ke jurnal yang dibalik", async () => {
    mocks.journalGet.mockResolvedValue({
      ...DETAIL,
      sourceType: "REVERSAL",
      isReversal: true,
      reversesEntryId: "ent-0",
      reversesJournalNumber: "JRN-202612-000000",
    });
    renderAt("/keuangan/jurnal/ent-2");

    expect(await screen.findByText("Pembalik")).toBeInTheDocument();
    const link = screen.getByRole("link", {
      name: "Membalik jurnal JRN-202612-000000",
    });
    expect(link).toHaveAttribute("href", "/keuangan/jurnal/ent-0");
    expect(screen.getAllByText("Pembalikan").length).toBeGreaterThan(0);
  });

  it("menampilkan status Dibalik dan tautan ke jurnal pembalik", async () => {
    mocks.journalGet.mockResolvedValue({
      ...DETAIL,
      isReversed: true,
      reversalEntryId: "ent-2",
      reversalJournalNumber: "JRN-202612-000002",
    });
    renderAt();

    expect(await screen.findByText("Dibalik")).toBeInTheDocument();
    const link = screen.getByRole("link", {
      name: "Dibalik oleh jurnal JRN-202612-000002",
    });
    expect(link).toHaveAttribute("href", "/keuangan/jurnal/ent-2");
  });

  it("menampilkan skeleton saat memuat", async () => {
    let resolveDetail!: (value: JournalDetail) => void;
    mocks.journalGet.mockImplementationOnce(
      () =>
        new Promise<JournalDetail>((resolve) => (resolveDetail = resolve)),
    );
    renderAt();

    expect(
      screen.getByRole("status", { name: "Memuat detail jurnal" }),
    ).toBeInTheDocument();
    resolveDetail(DETAIL);
    expect(
      await screen.findByRole("heading", { name: "Detail Jurnal" }),
    ).toBeInTheDocument();
  });

  it("galat MD03 ditampilkan apa adanya dan bisa dimuat ulang", async () => {
    const user = userEvent.setup();
    mocks.journalGet
      .mockRejectedValueOnce(
        new mocks.LedgerServiceError(
          "MD03: Jurnal tidak ditemukan.",
          "MD03",
        ),
      )
      .mockResolvedValueOnce(DETAIL);
    renderAt("/keuangan/jurnal/tidak-ada");

    expect(
      await screen.findByText("MD03: Jurnal tidak ditemukan."),
    ).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Muat ulang" }));
    await waitFor(() => expect(mocks.journalGet).toHaveBeenCalledTimes(2));
    expect(
      await screen.findByRole("heading", { name: "Detail Jurnal" }),
    ).toBeInTheDocument();
  });

  it("AUTH2 dari server ditampilkan sebagai penolakan akses", async () => {
    mocks.journalGet.mockRejectedValue(
      new mocks.LedgerServiceError(
        "AUTH2: Hanya OWNER atau ADMIN yang boleh membaca data keuangan ini.",
        "AUTH2",
      ),
    );
    renderAt();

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
