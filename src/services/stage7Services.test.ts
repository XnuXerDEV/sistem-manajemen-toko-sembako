import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  ApprovalServiceError,
  approvalApproverList,
  approvalGrant,
  pinResetForUser,
  pinSet,
  pinStatus,
} from "./approvalService";
import {
  CashServiceError,
  cashCountSubmit,
  cashExpenseRecord,
  cashFloatAdd,
  cashSessionClose,
  cashSessionCurrent,
  cashSessionGet,
  cashSessionList,
  cashSessionOpen,
} from "./cashService";
import {
  ReceivableServiceError,
  receivableCustomerGet,
  receivablePaymentRecord,
  receivableSummaryList,
} from "./receivableService";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("../lib/supabase", () => ({ supabase: { rpc: mocks.rpc } }));

beforeEach(() => {
  vi.clearAllMocks();
});

describe("approvalService", () => {
  it("pinStatus menormalkan field dan pinSet mengirim parameter", async () => {
    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          has_pin: true,
          locked: false,
          locked_seconds_remaining: 0,
          pin_updated_at: "2026-12-17T03:00:00Z",
        },
      },
      error: null,
    });
    await expect(pinStatus()).resolves.toEqual({
      hasPin: true,
      locked: false,
      lockedSecondsRemaining: 0,
      pinUpdatedAt: "2026-12-17T03:00:00Z",
    });

    mocks.rpc.mockResolvedValueOnce({
      data: { ok: true, data: { has_pin: true, pin_updated_at: "2026-12-17T04:00:00Z" } },
      error: null,
    });
    await pinSet({ newPin: "468135", currentPin: "204681" });
    expect(mocks.rpc).toHaveBeenLastCalledWith("pin_set", {
      p_new_pin: "468135",
      p_current_pin: "204681",
    });
  });

  it("meneruskan pesan AUTH3 dan detail lock dari pinSet", async () => {
    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: false,
        error: {
          code: "AUTH3",
          message:
            "Masukkan ulang password Anda sebelum membuat atau mengganti PIN.",
          required_max_age_seconds: 300,
        },
      },
      error: null,
    });
    await expect(
      pinSet({ newPin: "468135", currentPin: null }),
    ).rejects.toMatchObject({
      name: "ApprovalServiceError",
      code: "AUTH3",
      message:
        "Masukkan ulang password Anda sebelum membuat atau mengganti PIN.",
      details: { required_max_age_seconds: 300 },
    });
  });

  it("pinResetForUser, approver list, dan approvalGrant memakai argumen persis", async () => {
    mocks.rpc.mockResolvedValueOnce({
      data: { ok: true, data: { user_id: "u-2", has_pin: false } },
      error: null,
    });
    await expect(
      pinResetForUser({ userId: "u-2", reason: "Lupa PIN" }),
    ).resolves.toEqual({ userId: "u-2", hasPin: false });
    expect(mocks.rpc).toHaveBeenLastCalledWith("pin_reset_for_user", {
      p_user_id: "u-2",
      p_reason: "Lupa PIN",
    });

    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: { items: [{ user_id: "o-1", full_name: "Bu Sri", role: "OWNER" }] },
      },
      error: null,
    });
    await expect(approvalApproverList()).resolves.toEqual([
      { userId: "o-1", fullName: "Bu Sri", role: "OWNER" },
    ]);

    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          approval_id: "apr-1",
          action: "CASH_EXPENSE",
          expires_at: "2026-12-17T03:02:00Z",
          approver_name: "Bu Sri",
        },
      },
      error: null,
    });
    const subject = { op: "CASH_EXPENSE", cash_session_id: "s-1" };
    await expect(
      approvalGrant({
        approverUserId: "o-1",
        pin: "468135",
        action: "CASH_EXPENSE",
        subject,
        amount: "10000",
        deviceKey: "dev-1",
      }),
    ).resolves.toMatchObject({ approvalId: "apr-1", approverName: "Bu Sri" });
    expect(mocks.rpc).toHaveBeenLastCalledWith("approval_grant", {
      p_approver_user_id: "o-1",
      p_pin: "468135",
      p_action: "CASH_EXPENSE",
      p_subject: subject,
      p_amount: "10000",
      p_device_key: "dev-1",
    });
  });

  it("melempar error typed dengan code dan details", async () => {
    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: false,
        error: {
          code: "MD02",
          message: "PIN terkunci. Coba lagi dalam 30 detik.",
          locked_seconds_remaining: 30,
        },
      },
      error: null,
    });
    const error = await approvalGrant({
      approverUserId: "o-1",
      pin: "468135",
      action: "CASH_EXPENSE",
      subject: {},
      amount: "1",
      deviceKey: "dev-1",
    }).catch((caught: unknown) => caught);
    expect(error).toBeInstanceOf(ApprovalServiceError);
    expect(error).toMatchObject({
      code: "MD02",
      message: "PIN terkunci. Coba lagi dalam 30 detik.",
      details: { locked_seconds_remaining: 30 },
    });
  });
});

describe("cashService", () => {
  it("cashSessionOpen mengirim string BIGINT dan sesi kasir", async () => {
    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          cash_session_id: "s-1",
          status: "OPEN",
          opened_at: "2026-12-17T01:00:00Z",
          opening_float: 50000,
          idempotency_key: "idem-1",
        },
      },
      error: null,
    });
    const result = await cashSessionOpen({
      pin: "468135",
      openingFloat: "50000",
      idempotencyKey: "idem-1",
      cashierSession: { cashierSessionId: "cs-1", epoch: 2 },
    });
    expect(result).toMatchObject({ cashSessionId: "s-1", openingFloat: "50000" });
    expect(mocks.rpc).toHaveBeenCalledWith("cash_session_open", {
      p_pin: "468135",
      p_opening_float: "50000",
      p_idempotency_key: "idem-1",
      p_cashier_session_id: "cs-1",
      p_epoch: "2",
    });
  });

  it("cashSessionCurrent null dan cashSessionGet menormalkan BIGINT", async () => {
    mocks.rpc.mockResolvedValueOnce({
      data: { ok: true, data: { session: null } },
      error: null,
    });
    await expect(cashSessionCurrent()).resolves.toBeNull();

    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          cash_session_id: "s-1",
          status: "OPEN",
          opened_at: "2026-12-17T01:00:00Z",
          opened_by: "u-1",
          opened_by_name: "Siti",
          closed_at: null,
          closed_by: null,
          closed_by_name: null,
          movements: [
            {
              movement_id: "m-1",
              kind: "OPENING_FLOAT",
              direction: "IN",
              amount: 50000,
              category: null,
              note: null,
              ref_type: null,
              ref_id: null,
              created_by_name: "Siti",
              created_at: "2026-12-17T01:00:00Z",
            },
          ],
        },
      },
      error: null,
    });
    const detail = await cashSessionGet("s-1");
    expect(detail.movements[0]).toMatchObject({ amount: "50000", kind: "OPENING_FLOAT" });
    expect(detail.expectedAmount).toBeNull();
    expect(detail.difference).toBeNull();
  });

  it("cashSessionList hanya membaca nominal untuk sesi CLOSED", async () => {
    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          items: [
            {
              cash_session_id: "s-1",
              status: "OPEN",
              opened_at: "2026-12-17T01:00:00Z",
              opened_by_name: "Siti",
              closed_at: null,
              closed_by_name: null,
            },
            {
              cash_session_id: "s-2",
              status: "CLOSED",
              opened_at: "2026-12-16T01:00:00Z",
              opened_by_name: "Siti",
              closed_at: "2026-12-16T10:00:00Z",
              closed_by_name: "Siti",
              expected_amount: "100000",
              counted_amount: "95000",
              difference: "-5000",
              difference_reason: "Kurang receh",
            },
          ],
          total: 2,
          limit: 10,
          offset: 0,
        },
      },
      error: null,
    });
    const page = await cashSessionList({ limit: 10, offset: 0, status: "CLOSED" });
    expect(mocks.rpc).toHaveBeenCalledWith("cash_session_list", {
      p_limit: 10,
      p_offset: 0,
      p_status: "CLOSED",
    });
    expect(page.items[0]).toMatchObject({ expectedAmount: null, difference: null });
    expect(page.items[1]).toMatchObject({
      expectedAmount: "100000",
      countedAmount: "95000",
      difference: "-5000",
      differenceReason: "Kurang receh",
    });
  });

  it("mutasi kas mengirim parameter, denominasi, dan error CSH", async () => {
    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          cash_session_id: "s-1",
          status: "COUNTED",
          counted_amount: 150000,
          expected_amount: 150000,
          difference: 0,
          needs_reason: false,
          counted_by: "u-1",
          counted_at: "2026-12-17T02:00:00Z",
          idempotency_key: "idem-2",
        },
      },
      error: null,
    });
    const counted = await cashCountSubmit({
      cashSessionId: "s-1",
      countedAmount: "150000",
      denominations: { "100000": "1", "50000": "1" },
      idempotencyKey: "idem-2",
      cashierSession: null,
    });
    expect(counted).toMatchObject({ difference: "0", needsReason: false });
    expect(mocks.rpc).toHaveBeenLastCalledWith("cash_count_submit", {
      p_cash_session_id: "s-1",
      p_counted_amount: "150000",
      p_denominations: { "100000": "1", "50000": "1" },
      p_idempotency_key: "idem-2",
      p_cashier_session_id: null,
      p_epoch: null,
    });

    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          movement_id: "m-2",
          cash_session_id: "s-1",
          kind: "EXPENSE",
          amount: 10000,
          category: "OPERASIONAL",
          note: "Kertas struk",
          idempotency_key: "idem-3",
        },
      },
      error: null,
    });
    await cashExpenseRecord({
      cashSessionId: "s-1",
      amount: 10000,
      category: "OPERASIONAL",
      note: "Kertas struk",
      approvalId: "apr-1",
      idempotencyKey: "idem-3",
      cashierSession: { cashierSessionId: "cs-1", epoch: 1 },
    });
    expect(mocks.rpc).toHaveBeenLastCalledWith("cash_expense_record", {
      p_cash_session_id: "s-1",
      p_amount: "10000",
      p_category: "OPERASIONAL",
      p_note: "Kertas struk",
      p_approval_id: "apr-1",
      p_idempotency_key: "idem-3",
      p_cashier_session_id: "cs-1",
      p_epoch: "1",
    });

    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          movement_id: "m-3",
          cash_session_id: "s-1",
          kind: "FLOAT_ADDITION",
          amount: 25000,
          idempotency_key: "idem-4",
        },
      },
      error: null,
    });
    await expect(
      cashFloatAdd({
        cashSessionId: "s-1",
        amount: "25000",
        approvalId: "apr-2",
        idempotencyKey: "idem-4",
      }),
    ).resolves.toMatchObject({ amount: "25000", kind: "FLOAT_ADDITION" });

  });

  it("cashSessionClose mengirim alasan dan melempar CSH02 tanpa detail saldo", async () => {
    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          cash_session_id: "s-1",
          status: "CLOSED",
          expected_amount: "150000",
          counted_amount: "145000",
          difference: "-5000",
          difference_reason: "Kurang receh",
          closed_by: "u-1",
          closed_at: "2026-12-17T03:00:00Z",
          idempotency_key: "idem-5",
        },
      },
      error: null,
    });
    const closed = await cashSessionClose({
      cashSessionId: "s-1",
      pin: "468135",
      reason: "Kurang receh",
      idempotencyKey: "idem-5",
    });
    expect(closed).toMatchObject({
      difference: "-5000",
      differenceReason: "Kurang receh",
    });
    expect(mocks.rpc).toHaveBeenLastCalledWith("cash_session_close", {
      p_cash_session_id: "s-1",
      p_pin: "468135",
      p_reason: "Kurang receh",
      p_idempotency_key: "idem-5",
      p_cashier_session_id: null,
      p_epoch: null,
    });

    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: false,
        error: {
          code: "CSH02",
          message: "Saldo kas laci tidak cukup.",
          cash_session_id: "s-1",
        },
      },
      error: null,
    });
    const error = await cashExpenseRecord({
      cashSessionId: "s-1",
      amount: "999999",
      category: "LAINNYA",
      note: "Belanja",
      approvalId: null,
      idempotencyKey: "idem-6",
    }).catch((caught: unknown) => caught);
    expect(error).toBeInstanceOf(CashServiceError);
    expect(error).toMatchObject({
      code: "CSH02",
      message: "Saldo kas laci tidak cukup.",
    });
  });
});

describe("receivableService", () => {
  it("receivableSummaryList memetakan totals dan filter", async () => {
    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          items: [
            {
              customer_id: "c-1",
              customer_name: "Warung Sari",
              customer_phone: "0812",
              outstanding: 15000,
              open_receivable_count: 1,
              oldest_open_date: "2026-12-01",
            },
          ],
          total: 1,
          totals: { total_outstanding: "15000", open_receivable_count: 1 },
          limit: 20,
          offset: 0,
        },
      },
      error: null,
    });
    const page = await receivableSummaryList({
      search: "sari",
      onlyOutstanding: false,
      limit: 20,
      offset: 0,
    });
    expect(mocks.rpc).toHaveBeenCalledWith("receivable_summary_list", {
      p_search: "sari",
      p_only_outstanding: false,
      p_limit: 20,
      p_offset: 0,
    });
    expect(page).toMatchObject({
      totalOutstanding: "15000",
      totalOpenReceivableCount: 1,
      total: 1,
    });
    expect(page.items[0]).toMatchObject({ outstanding: "15000", customerId: "c-1" });
  });

  it("receivableCustomerGet menormalkan daftar piutang dan pembayaran", async () => {
    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          customer_id: "c-1",
          customer_name: "Warung Sari",
          customer_phone: "0812",
          customer_category: "GROSIR",
          customer_is_active: true,
          outstanding: 15000,
          open_receivable_count: 1,
          receivables: [
            {
              receivable_id: "r-1",
              sale_id: "sale-1",
              sale_number: "SAL-001",
              sold_at: "2026-12-01T03:00:00Z",
              created_at: "2026-12-01T03:00:00Z",
              original_amount: "20000",
              paid_total: "5000",
              remaining: "15000",
              status: "OPEN",
            },
          ],
          payments: [
            {
              payment_id: "p-1",
              payment_group_id: "g-1",
              payment_number: "RCP-001",
              receivable_id: "r-1",
              sale_number: "SAL-001",
              amount: "5000",
              method: "CASH",
              paid_at: "2026-12-10T03:00:00Z",
              note: null,
              received_by_name: "Siti",
            },
          ],
        },
      },
      error: null,
    });
    const detail = await receivableCustomerGet("c-1");
    expect(detail).toMatchObject({
      customerId: "c-1",
      outstanding: "15000",
      openReceivableCount: 1,
    });
    expect(detail.receivables[0]).toMatchObject({
      originalAmount: "20000",
      remaining: "15000",
    });
    expect(detail.payments[0]).toMatchObject({ paymentNumber: "RCP-001", amount: "5000" });
  });

  it("receivablePaymentRecord mengirim argumen dan melempar RCV02 dengan details", async () => {
    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          payment_group_id: "g-1",
          payment_number: "RCP-002",
          customer_id: "c-1",
          amount: "15000",
          method: "CASH",
          paid_at: "2026-12-17T03:00:00Z",
          note: "Lunas",
          allocations: [
            {
              payment_id: "p-2",
              receivable_id: "r-1",
              sale_id: "sale-1",
              amount: "15000",
              paid_total: "20000",
              remaining: "0",
              status: "PAID",
            },
          ],
          receivable_count: 1,
          total_outstanding_before: "15000",
          remaining_total_after: "0",
          idempotency_key: "idem-7",
        },
      },
      error: null,
    });
    const result = await receivablePaymentRecord({
      customerId: "c-1",
      amount: "15000",
      method: "CASH",
      approvalId: "apr-3",
      note: "Lunas",
      idempotencyKey: "idem-7",
      cashierSession: { cashierSessionId: "cs-1", epoch: 3 },
    });
    expect(result).toMatchObject({
      paymentNumber: "RCP-002",
      receivableCount: 1,
      remainingTotalAfter: "0",
    });
    expect(mocks.rpc).toHaveBeenCalledWith("receivable_payment_record", {
      p_customer_id: "c-1",
      p_amount: "15000",
      p_method: "CASH",
      p_approval_id: "apr-3",
      p_note: "Lunas",
      p_idempotency_key: "idem-7",
      p_cashier_session_id: "cs-1",
      p_epoch: "3",
    });

    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: false,
        error: {
          code: "RCV02",
          message: "Pembayaran melebihi saldo piutang pelanggan.",
          total_outstanding: 15000,
        },
      },
      error: null,
    });
    const error = await receivablePaymentRecord({
      customerId: "c-1",
      amount: "99999",
      method: "TRANSFER",
      approvalId: null,
      note: null,
      idempotencyKey: "idem-8",
    }).catch((caught: unknown) => caught);
    expect(error).toBeInstanceOf(ReceivableServiceError);
    expect(error).toMatchObject({
      code: "RCV02",
      details: { total_outstanding: 15000 },
    });
  });
});
