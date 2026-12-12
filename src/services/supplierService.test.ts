import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  getSupplier,
  listSuppliers,
  SupplierServiceError,
  upsertSupplier,
} from "./supplierService";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("../lib/supabase", () => ({ supabase: { rpc: mocks.rpc } }));

const supplier = {
  id: "supplier-1",
  name: "Sumber Pangan",
  contact_person: "Siti",
  phone: "021-1234567",
  address: "Jakarta",
  notes: "Kirim pagi",
  is_active: true,
};

beforeEach(() => {
  vi.clearAllMocks();
  mocks.rpc.mockResolvedValue({
    data: { ok: true, data: supplier },
    error: null,
  });
});

describe("supplierService", () => {
  it.each([
    ["ACTIVE", "ACTIVE"],
    ["INACTIVE", "INACTIVE"],
    ["ALL", "ALL"],
  ] as const)(
    "meneruskan filter status %s ke RPC daftar supplier",
    async (status, expected) => {
      mocks.rpc.mockResolvedValue({
        data: {
          ok: true,
          data: { items: [supplier], total: 51, limit: 50, offset: 50 },
        },
        error: null,
      });

      await expect(
        listSuppliers({
          search: "pangan",
          status,
          limit: 50,
          offset: 50,
        }),
      ).resolves.toEqual({
        items: [supplier],
        total: 51,
        limit: 50,
        offset: 50,
      });
      expect(mocks.rpc).toHaveBeenCalledWith("master_supplier_list", {
        p_search: "pangan",
        p_status: expected,
        p_limit: 50,
        p_offset: 50,
      });
    },
  );

  it("memanggil detail dan upsert dengan nama parameter RPC yang benar", async () => {
    await getSupplier("supplier-1");
    expect(mocks.rpc).toHaveBeenCalledWith("master_supplier_get", {
      p_id: "supplier-1",
    });

    await upsertSupplier({
      id: supplier.id,
      name: supplier.name,
      contactPerson: supplier.contact_person,
      phone: supplier.phone,
      address: supplier.address,
      notes: supplier.notes,
      isActive: false,
    });
    expect(mocks.rpc).toHaveBeenLastCalledWith("master_supplier_upsert", {
      p_name: supplier.name,
      p_contact_person: supplier.contact_person,
      p_phone: supplier.phone,
      p_address: supplier.address,
      p_notes: supplier.notes,
      p_is_active: false,
      p_id: supplier.id,
    });
  });

  it("mempertahankan pesan MD01 dari server", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: false,
        code: "MD01",
        message: "Nama supplier sudah digunakan.",
      },
      error: null,
    });

    await expect(
      upsertSupplier({
        name: supplier.name,
        contactPerson: "",
        phone: "",
        address: "",
        notes: "",
        isActive: true,
      }),
    ).rejects.toMatchObject({
      name: "SupplierServiceError",
      code: "MD01",
      message: "Nama supplier sudah digunakan.",
    } satisfies Partial<SupplierServiceError>);
  });

  it("mengubah AUTH2 menjadi pesan izin generik dan menangani MD03", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: false,
        code: "AUTH2",
        message: "Hanya OWNER atau ADMIN boleh membaca biaya referensi.",
      },
      error: null,
    });
    await expect(getSupplier("supplier-1")).rejects.toMatchObject({
      code: "AUTH2",
      message: "Anda tidak memiliki izin untuk tindakan ini.",
    });

    mocks.rpc.mockResolvedValue({
      data: { ok: false, code: "MD03", message: "Supplier tidak ditemukan." },
      error: null,
    });
    await expect(getSupplier("missing")).rejects.toMatchObject({
      code: "MD03",
      message: "Supplier tidak ditemukan.",
    });
  });
});
