import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  addCustomerNote,
  customerPhoneError,
  getCustomer,
  listCustomers,
  upsertCustomer,
} from "./customerService";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("../lib/supabase", () => ({ supabase: { rpc: mocks.rpc } }));

const customer = {
  id: "customer-1",
  name: "Warung Sari",
  phone: "+62 812-3456-7890",
  address: "Jakarta",
  category: "GROSIR" as const,
  is_active: true,
};
const note = {
  note: "Ambil beras setiap Senin.",
  created_at: "2026-12-10T03:00:00Z",
  created_by: "Siti Kasir",
};

beforeEach(() => {
  vi.clearAllMocks();
  mocks.rpc.mockResolvedValue({
    data: { ok: true, data: customer },
    error: null,
  });
});

describe("customerService", () => {
  it.each([
    ["ACTIVE", "ACTIVE"],
    ["INACTIVE", "INACTIVE"],
    ["ALL", "ALL"],
  ] as const)(
    "meneruskan filter status %s ke RPC daftar pelanggan",
    async (status, expected) => {
      mocks.rpc.mockResolvedValue({
        data: {
          ok: true,
          data: { items: [customer], total: 101, limit: 50, offset: 50 },
        },
        error: null,
      });

      await expect(
        listCustomers({
          search: "+62 812",
          category: "GROSIR",
          status,
          limit: 50,
          offset: 50,
        }),
      ).resolves.toEqual({
        items: [customer],
        total: 101,
        limit: 50,
        offset: 50,
      });
      expect(mocks.rpc).toHaveBeenCalledWith("master_customer_list", {
        p_search: "+62 812",
        p_category: "GROSIR",
        p_status: expected,
        p_limit: 50,
        p_offset: 50,
      });
    },
  );

  it("mengirim telepon sesuai input tanpa menormalisasinya di klien", async () => {
    await upsertCustomer({
      name: customer.name,
      phone: customer.phone,
      address: customer.address ?? "",
      category: customer.category,
      isActive: true,
    });
    expect(mocks.rpc).toHaveBeenCalledWith("master_customer_upsert", {
      p_name: customer.name,
      p_phone: "+62 812-3456-7890",
      p_address: customer.address,
      p_category: "GROSIR",
      p_is_active: true,
      p_id: null,
    });
  });

  it("memvalidasi bentuk telepon tanpa mengubah nilainya", async () => {
    expect(customerPhoneError("08 12-3456-7890")).toBeNull();
    expect(customerPhoneError("+62 (812) 3456.7890")).toBeNull();
    expect(customerPhoneError("0812/3456")).toContain("Gunakan angka");

    await expect(
      upsertCustomer({
        name: "Warung",
        phone: "0812/3456",
        address: "",
        category: "UMUM",
        isActive: true,
      }),
    ).rejects.toMatchObject({ code: "MD02" });
    expect(mocks.rpc).not.toHaveBeenCalled();
  });

  it("membaca detail beserta catatan dan menambah catatan melalui RPC", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: { ...customer, notes: [note] },
      },
      error: null,
    });
    await expect(getCustomer(customer.id)).resolves.toEqual({
      ...customer,
      notes: [note],
    });
    expect(mocks.rpc).toHaveBeenCalledWith("master_customer_get", {
      p_id: customer.id,
    });

    mocks.rpc.mockResolvedValue({ data: { ok: true, data: note }, error: null });
    await expect(addCustomerNote(customer.id, note.note)).resolves.toEqual(note);
    expect(mocks.rpc).toHaveBeenLastCalledWith("master_customer_note_add", {
      p_customer_id: customer.id,
      p_note: note.note,
    });
  });

  it("menolak catatan kosong atau lebih dari 1000 karakter sebelum RPC", async () => {
    await expect(addCustomerNote(customer.id, "   ")).rejects.toMatchObject({
      code: "MD02",
    });
    await expect(addCustomerNote(customer.id, "x".repeat(1001))).rejects.toMatchObject({
      code: "MD02",
    });
    expect(mocks.rpc).not.toHaveBeenCalled();
  });

  it("memetakan galat server dan tidak membocorkan pesan AUTH2 tentang biaya", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: false,
        code: "MD01",
        message: "Nomor telepon pelanggan sudah digunakan.",
      },
      error: null,
    });
    await expect(
      upsertCustomer({
        name: "Warung",
        phone: "08123456789",
        address: "",
        category: "UMUM",
        isActive: true,
      }),
    ).rejects.toMatchObject({
      code: "MD01",
      message: "Nomor telepon pelanggan sudah digunakan.",
    });

    mocks.rpc.mockResolvedValue({
      data: { ok: false, code: "MD02", message: "Kategori pelanggan tidak valid." },
      error: null,
    });
    await expect(
      listCustomers({
        search: "",
        category: null,
        status: "ACTIVE",
        limit: 50,
        offset: 0,
      }),
    ).rejects.toMatchObject({ code: "MD02", message: "Kategori pelanggan tidak valid." });

    mocks.rpc.mockResolvedValue({
      data: { ok: false, code: "MD03", message: "Pelanggan tidak ditemukan." },
      error: null,
    });
    await expect(getCustomer("missing")).rejects.toMatchObject({
      code: "MD03",
      message: "Pelanggan tidak ditemukan.",
    });

    mocks.rpc.mockResolvedValue({
      data: {
        ok: false,
        code: "AUTH2",
        message: "Hanya OWNER atau ADMIN boleh membaca biaya referensi.",
      },
      error: null,
    });
    await expect(getCustomer("customer-1")).rejects.toMatchObject({
      code: "AUTH2",
      message: "Anda tidak memiliki izin untuk tindakan ini.",
    });
  });
});
