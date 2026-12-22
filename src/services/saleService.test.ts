import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  saleCreate,
  saleGet,
  saleList,
  salePreview,
  SaleServiceError,
} from "./saleService";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("../lib/supabase", () => ({ supabase: { rpc: mocks.rpc } }));

beforeEach(() => {
  vi.clearAllMocks();
});

const PREVIEW_DATA = {
  ok: true,
  data: {
    customer_id: null,
    lines: [
      {
        product_id: "p-1",
        product_name: "Beras Pandan Wangi",
        sku: "BRG-001",
        unit_id: "u-kg",
        unit_code: "kg",
        unit_name: "Kilogram",
        quantity: 1.5,
        base_quantity: 1.5,
        use_wholesale: false,
        price_source: "NORMAL",
        unit_price: 12300,
        line_subtotal: 18450,
        discount_amount: 0,
        line_net: 18450,
        below_cost: false,
        store_available_base_quantity: 10,
        issues: [],
      },
    ],
    subtotal: 18450,
    discount_total: 0,
    total_exact: 18450,
    total_if_cash: 18500,
    rounding_if_cash: 50,
    payment: {
      cash_received: 20000,
      qris: 0,
      transfer: 0,
      non_cash: 0,
      total_final: 18500,
      rounding: 50,
      cash_due: 18500,
      change: 1500,
      payment_valid: true,
      payment_issue: null,
      credit: 0,
    },
    can_checkout: true,
    cash_session_open: true,
    needs_cash_session: false,
    approvals_required: [
      {
        action: "BELOW_COST_SALE",
        subject: { product_id: "p-1", line_net: 18450 },
        amount: 18450,
      },
    ],
  },
};

describe("saleService", () => {
  it("sale_preview mengirim nominal pembayaran & diskon sebagai JSON number", async () => {
    mocks.rpc.mockResolvedValue({ data: PREVIEW_DATA, error: null });

    const result = await salePreview({
      lines: [
        {
          productId: "p-1",
          unitId: "u-kg",
          quantity: "1.5",
          useWholesale: false,
          discountAmount: "",
        },
      ],
      customerId: null,
      payment: { qris: "5000" },
      cashierSession: { cashierSessionId: "cs-1", epoch: 3 },
    });

    expect(mocks.rpc).toHaveBeenCalledWith("sale_preview", {
      p_lines: [
        {
          product_id: "p-1",
          unit_id: "u-kg",
          quantity: "1.5",
          use_wholesale: false,
          discount_amount: 0,
        },
      ],
      p_customer_id: null,
      p_payment: {
        cash_received: 0,
        qris: 5000,
        transfer: 0,
        credit: 0,
      },
      p_cashier_session_id: "cs-1",
      p_epoch: "3",
    });
    expect(result.totalFinal).toBeNull();
    expect(result.rounding).toBeNull();
    expect(result.payment?.totalFinal).toBe("18500");
    expect(result.payment?.rounding).toBe("50");
    expect(result.payment?.change).toBe("1500");
    expect(result.payment?.paymentValid).toBe(true);
    expect(result.approvalsRequired[0]).toEqual({
      action: "BELOW_COST_SALE",
      subject: { product_id: "p-1", line_net: 18450 },
      amount: "18450",
    });
  });

  it("sale_preview membaca total_final dan rounding tingkat atas saat payment NULL", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          ...PREVIEW_DATA.data,
          payment: null,
          total_final: 18500,
          rounding: 50,
        },
      },
      error: null,
    });

    const result = await salePreview({
      lines: [
        {
          productId: "p-1",
          unitId: "u-kg",
          quantity: "1.5",
          useWholesale: false,
          discountAmount: "0",
        },
      ],
      customerId: null,
      payment: null,
    });

    expect(mocks.rpc).toHaveBeenCalledWith("sale_preview", {
      p_lines: [
        {
          product_id: "p-1",
          unit_id: "u-kg",
          quantity: "1.5",
          use_wholesale: false,
          discount_amount: 0,
        },
      ],
      p_customer_id: null,
      p_payment: null,
    });
    const previewArgs = mocks.rpc.mock.calls[0][1] as Record<string, unknown>;
    expect(previewArgs).not.toHaveProperty("p_cashier_session_id");
    expect(previewArgs).not.toHaveProperty("p_epoch");
    expect(result.payment).toBeNull();
    expect(result.totalFinal).toBe("18500");
    expect(result.rounding).toBe("50");
  });

  it("menolak nominal pembayaran yang bukan bilangan bulat Rupiah", async () => {
    await expect(
      salePreview({
        lines: [
          {
            productId: "p-1",
            unitId: "u-kg",
            quantity: "1",
            useWholesale: false,
            discountAmount: "0",
          },
        ],
        customerId: null,
        payment: { qris: "-500" },
      }),
    ).rejects.toBeInstanceOf(SaleServiceError);
    expect(mocks.rpc).not.toHaveBeenCalled();
  });

  it("sale_create mengirim p_approvals, diskon number, dan pembayaran number", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          sale_id: "sale-1",
          sale_number: "SAL-202612-014",
          sold_at: "2026-12-16T02:22:00Z",
          total_exact: 12300,
          rounding_amount: 200,
          total_final: 12500,
          cash_received: 10000,
          cash_due: 7500,
          change_given: 2500,
          qris_amount: 5000,
          transfer_amount: 0,
          credit_amount: 0,
          lines: [
            {
              product_id: "p-1",
              product_name: "Beras Pandan Wangi",
              quantity: 1,
              unit_price: 12300,
              line_net: 12300,
            },
          ],
          idempotency_key: "key-1",
        },
      },
      error: null,
    });

    const saved = await saleCreate({
      lines: [
        {
          productId: "p-1",
          unitId: "u-kg",
          quantity: "1",
          useWholesale: false,
          discountAmount: "1500",
        },
      ],
      customerId: "c-1",
      payment: {
        cashReceived: "10000",
        qris: "5000",
        transfer: "0",
        credit: "0",
      },
      approvals: {
        discountApprovalId: "appr-disc",
        belowCostApprovalId: null,
      },
      idempotencyKey: "key-1",
      cashierSession: { cashierSessionId: "cs-1", epoch: "3" },
    });

    expect(mocks.rpc).toHaveBeenCalledWith("sale_create", {
      p_lines: [
        {
          product_id: "p-1",
          unit_id: "u-kg",
          quantity: "1",
          use_wholesale: false,
          discount_amount: 1500,
        },
      ],
      p_customer_id: "c-1",
      p_payment: {
        cash_received: 10000,
        qris: 5000,
        transfer: 0,
        credit: 0,
      },
      p_approvals: {
        discount_approval_id: "appr-disc",
      },
      p_idempotency_key: "key-1",
      p_cashier_session_id: "cs-1",
      p_epoch: "3",
    });
    const sent = mocks.rpc.mock.calls[0][1];
    expect(sent.p_approvals).not.toHaveProperty("below_cost_approval_id");
    expect(saved.saleId).toBe("sale-1");
    expect(saved.changeGiven).toBe("2500");
  });

  it("sale_create tanpa approval mengirim p_approvals objek kosong", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          sale_id: "sale-1",
          sale_number: "SAL-202612-014",
          sold_at: "2026-12-16T02:22:00Z",
          total_exact: 12300,
          rounding_amount: 200,
          total_final: 12500,
          cash_received: 10000,
          cash_due: 7500,
          change_given: 2500,
          qris_amount: 5000,
          transfer_amount: 0,
          credit_amount: 0,
          lines: [],
          idempotency_key: "key-1",
        },
      },
      error: null,
    });

    await saleCreate({
      lines: [],
      customerId: null,
      payment: { cashReceived: "10000", qris: "5000", transfer: "0", credit: "0" },
      approvals: { discountApprovalId: null, belowCostApprovalId: null },
      idempotencyKey: "key-1",
    });

    const sent = mocks.rpc.mock.calls[0][1];
    expect(sent.p_approvals).toEqual({});
    expect(sent.p_approvals).not.toHaveProperty("discount_approval_id");
    expect(sent.p_approvals).not.toHaveProperty("below_cost_approval_id");
    // Tanpa sesi kasir perangkat (OWNER/ADMIN): kunci sesi dihilangkan, bukan null.
    expect(sent).not.toHaveProperty("p_cashier_session_id");
    expect(sent).not.toHaveProperty("p_epoch");
  });

  it("sale_create dengan kedua approval mengirim kedua kunci", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          sale_id: "sale-1",
          sale_number: "SAL-202612-014",
          sold_at: "2026-12-16T02:22:00Z",
          total_exact: 12300,
          rounding_amount: 200,
          total_final: 12500,
          cash_received: 10000,
          cash_due: 7500,
          change_given: 2500,
          qris_amount: 5000,
          transfer_amount: 0,
          credit_amount: 0,
          lines: [],
          idempotency_key: "key-1",
        },
      },
      error: null,
    });

    await saleCreate({
      lines: [],
      customerId: null,
      payment: { cashReceived: "10000", qris: "5000", transfer: "0", credit: "0" },
      approvals: {
        discountApprovalId: "appr-disc",
        belowCostApprovalId: "appr-cost",
      },
      idempotencyKey: "key-1",
    });

    const sent = mocks.rpc.mock.calls[0][1];
    expect(sent.p_approvals).toEqual({
      discount_approval_id: "appr-disc",
      below_cost_approval_id: "appr-cost",
    });
  });

  it("meneruskan details issues & payment_issue pada galat SAL01", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: false,
        error: {
          code: "SAL01",
          message: "Keranjang atau pembayaran belum valid.",
          issues: [
            {
              product_id: "p-1",
              issues: [
                {
                  code: "STK02",
                  message: "Stok Toko tidak mencukupi. Minta pemindahan dari Gudang.",
                },
              ],
            },
          ],
          payment_issue: {
            code: "PAY01",
            message: "Pembayaran kurang Rp1.000.",
          },
        },
      },
      error: null,
    });

    await expect(
      saleCreate({
        lines: [
          {
            productId: "p-1",
            unitId: "u-kg",
            quantity: "1",
            useWholesale: false,
            discountAmount: "0",
          },
        ],
        customerId: null,
        payment: { cashReceived: "0", qris: "0", transfer: "0", credit: "0" },
        approvals: { discountApprovalId: null, belowCostApprovalId: null },
        idempotencyKey: "key-2",
      }),
    ).rejects.toMatchObject({
      name: "SaleServiceError",
      code: "SAL01",
      details: {
        payment_issue: {
          code: "PAY01",
          message: "Pembayaran kurang Rp1.000.",
        },
      },
    });
  });

  it("sale_get kasir tanpa field modal/laba diparse sebagai null dan alokasi kosong", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          sale_id: "sale-1",
          sale_number: "SAL-202612-014",
          sold_at: "2026-12-16T02:22:00Z",
          status: "POSTED",
          void_number: null,
          voided_at: null,
          void_reason: null,
          voided_by: null,
          voided_by_name: null,
          return_status: "NONE",
          cashier_user_id: "u-cashier",
          cashier_user_name: "Siti Rahma",
          cash_session_id: "cs-1",
          customer_id: null,
          customer_name: null,
          subtotal: 12300,
          discount_total: 0,
          total_exact: 12300,
          rounding_amount: 200,
          total_final: 12500,
          cash_received: 10000,
          cash_due: 7500,
          change_given: 2500,
          qris_amount: 5000,
          transfer_amount: 0,
          credit_amount: 0,
          receivable_id: null,
          receivable_remaining: null,
          receivable_status: null,
          has_discount: false,
          has_below_cost: false,
          payments: [{ method: "CASH", amount: 7500 }],
          lines: [
            {
              line_no: 1,
              product_id: "p-1",
              sku: "BRG-001",
              product_name: "Beras Pandan Wangi",
              unit_id: "u-kg",
              quantity: 1,
              base_quantity: 1,
              returned_quantity: 0,
              price_source: "NORMAL",
              unit_price: 12300,
              line_subtotal: 12300,
              discount_amount: 0,
              line_net: 12300,
            },
          ],
        },
      },
      error: null,
    });

    const detail = await saleGet("sale-1");
    expect(mocks.rpc).toHaveBeenCalledWith("sale_get", {
      p_sale_id: "sale-1",
    });
    expect(detail.grossProfit).toBeNull();
    expect(detail.status).toBe("POSTED");
    expect(detail.returnStatus).toBe("NONE");
    expect(detail.voidNumber).toBeNull();
    expect(detail.lines[0].returnedQuantity).toBe("0");
    expect(detail.lines[0].cogsAmount).toBeNull();
    expect(detail.lines[0].grossProfit).toBeNull();
    expect(detail.lines[0].belowCost).toBeNull();
    expect(detail.lines[0].allocations).toEqual([]);
  });

  it("sale_get manajer membaca modal, laba, alokasi batch, dan kuantitas kanonik", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          sale_id: "sale-1",
          sale_number: "SAL-202612-014",
          sold_at: "2026-12-16T02:22:00Z",
          status: "VOIDED",
          void_number: "VOID-202612-003",
          voided_at: "2026-12-16T03:00:00Z",
          void_reason: "Salah input jumlah barang",
          voided_by: "u-admin",
          voided_by_name: "Budi Admin",
          return_status: "FULL",
          cashier_user_id: "u-cashier",
          cashier_user_name: "Siti Rahma",
          cash_session_id: "cs-1",
          customer_id: "c-1",
          customer_name: "Ibu Sari",
          subtotal: 12300,
          discount_total: 1500,
          total_exact: 10800,
          rounding_amount: 0,
          total_final: 10800,
          cash_received: 11000,
          cash_due: 10800,
          change_given: 200,
          qris_amount: 0,
          transfer_amount: 0,
          credit_amount: 0,
          receivable_id: null,
          receivable_remaining: null,
          receivable_status: null,
          has_discount: true,
          has_below_cost: true,
          gross_profit: 1500,
          payments: [{ method: "CASH", amount: 10800 }],
          lines: [
            {
              line_no: 1,
              product_id: "p-1",
              sku: "BRG-001",
              product_name: "Beras Pandan Wangi",
              unit_id: "u-kg",
              quantity: "1.500",
              base_quantity: "1.500",
              returned_quantity: "0.500",
              price_source: "NORMAL",
              unit_price: 12300,
              line_subtotal: 18450,
              discount_amount: 1500,
              line_net: 16950,
              cogs_amount: 13950,
              gross_profit: 3000,
              below_cost: true,
              allocations: [
                {
                  batch_id: "b-1",
                  batch_code: "B-0194",
                  quantity: "1.500",
                  unit_cost: 9300,
                },
              ],
            },
          ],
        },
      },
      error: null,
    });

    const detail = await saleGet("sale-1");
    expect(detail.status).toBe("VOIDED");
    expect(detail.voidNumber).toBe("VOID-202612-003");
    expect(detail.voidedByName).toBe("Budi Admin");
    expect(detail.voidReason).toBe("Salah input jumlah barang");
    expect(detail.returnStatus).toBe("FULL");
    expect(detail.lines[0].returnedQuantity).toBe("0.5");
    expect(detail.grossProfit).toBe("1500");
    expect(detail.lines[0].quantity).toBe("1.5");
    expect(detail.lines[0].cogsAmount).toBe("13950");
    expect(detail.lines[0].grossProfit).toBe("3000");
    expect(detail.lines[0].belowCost).toBe(true);
    expect(detail.lines[0].allocations[0]).toEqual({
      batchId: "b-1",
      batchCode: "B-0194",
      quantity: "1.5",
      unitCost: "9300",
    });
  });

  it("sale_list memparse field opsional yang absen sebagai null", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          items: [
            {
              sale_id: "sale-1",
              sale_number: "SAL-202612-014",
              sold_at: "2026-12-16T02:22:00Z",
              status: "POSTED",
              void_number: null,
              voided_at: null,
              void_reason: null,
              voided_by: null,
              voided_by_name: null,
              cashier_user_id: "u-cashier",
              cashier_user_name: "Siti Rahma",
              cash_session_id: "cs-1",
              customer_id: null,
              customer_name: null,
              total_exact: 12300,
              rounding_amount: 200,
              total_final: 12500,
              credit_amount: 0,
              receivable_remaining: null,
              has_discount: false,
              has_below_cost: false,
              gross_profit: 1500,
              return_status: "NONE",
            },
          ],
          total: 1,
          limit: 20,
          offset: 0,
        },
      },
      error: null,
    });

    const page = await saleList({ from: "2026-12-01", limit: 20, offset: 0 });
    expect(mocks.rpc).toHaveBeenCalledWith("sale_list", {
      p_from: "2026-12-01",
      p_to: null,
      p_customer_id: null,
      p_cashier_user_id: null,
      p_limit: 20,
      p_offset: 0,
    });
    expect(page.total).toBe(1);
    expect(page.items[0].status).toBe("POSTED");
    expect(page.items[0].voidNumber).toBeNull();
    expect(page.items[0].cashAmount).toBeNull();
    expect(page.items[0].qrisAmount).toBeNull();
    expect(page.items[0].transferAmount).toBeNull();
    expect(page.items[0].grossProfit).toBe("1500");
    expect(page.items[0].returnStatus).toBe("NONE");
    expect(page.items[0].returnedTotalAmount).toBeNull();
    expect(page.items[0].cogsAmount).toBeNull();
  });

  it("sale_list parse return_status NONE/PARTIAL/FULL dari server", async () => {
    const items = ["NONE", "PARTIAL", "FULL"].map((status, i) => ({
      sale_id: `sale-${i + 1}`,
      sale_number: `SAL-202612-0${i + 14}`,
      sold_at: "2026-12-16T02:22:00Z",
      status: "POSTED",
      void_number: null,
      voided_at: null,
      void_reason: null,
      voided_by: null,
      voided_by_name: null,
      cashier_user_id: "u-cashier",
      cashier_user_name: "Siti Rahma",
      cash_session_id: "cs-1",
      customer_id: null,
      customer_name: null,
      total_exact: 12300,
      rounding_amount: 200,
      total_final: 12500,
      credit_amount: 0,
      receivable_remaining: null,
      has_discount: false,
      has_below_cost: false,
      gross_profit: 1500,
      return_status: status,
      returned_total_amount: status === "PARTIAL" ? 16950 : null,
    }));
    mocks.rpc.mockResolvedValue({
      data: { ok: true, data: { items, total: 3, limit: 20, offset: 0 } },
      error: null,
    });

    const page = await saleList({ limit: 20, offset: 0 });
    expect(page.items.map((it) => it.returnStatus)).toEqual([
      "NONE",
      "PARTIAL",
      "FULL",
    ]);
    expect(page.items.map((it) => it.returnedTotalAmount)).toEqual([
      null,
      "16950",
      null,
    ]);
  });

  it("sale_list kasir tanpa kunci biaya memparse returned_total_amount string/null", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          items: [
            {
              sale_id: "sale-1",
              sale_number: "SAL-202612-014",
              sold_at: "2026-12-16T02:22:00Z",
              status: "POSTED",
              void_number: null,
              voided_at: null,
              void_reason: null,
              voided_by: null,
              voided_by_name: null,
              cashier_user_id: "u-k2",
              cashier_user_name: "Budi Santoso",
              cash_session_id: "cs-1",
              customer_id: null,
              customer_name: null,
              total_exact: 12300,
              rounding_amount: 200,
              total_final: 12500,
              credit_amount: 0,
              receivable_remaining: null,
              has_discount: false,
              has_below_cost: true,
              return_status: "FULL",
              returned_total_amount: "12500",
            },
          ],
          total: 1,
          limit: 20,
          offset: 0,
        },
      },
      error: null,
    });

    const page = await saleList({ limit: 20, offset: 0 });
    expect(page.items[0].cashierUserId).toBe("u-k2");
    expect(page.items[0].grossProfit).toBeNull();
    expect(page.items[0].cogsAmount).toBeNull();
    expect(page.items[0].returnStatus).toBe("FULL");
    expect(page.items[0].returnedTotalAmount).toBe("12500");
  });
});
