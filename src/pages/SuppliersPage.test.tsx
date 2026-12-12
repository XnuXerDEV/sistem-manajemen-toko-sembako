import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { SuppliersPage } from "./SuppliersPage";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  listSuppliers: vi.fn(),
  getSupplier: vi.fn(),
  upsertSupplier: vi.fn(),
}));

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/supplierService", () => ({
  SupplierServiceError: class SupplierServiceError extends Error {
    code?: string;
    constructor(message: string, code?: string) {
      super(message);
      this.code = code;
    }
  },
  listSuppliers: mocks.listSuppliers,
  getSupplier: mocks.getSupplier,
  upsertSupplier: mocks.upsertSupplier,
}));

const supplier = {
  id: "supplier-1",
  name: "Sumber Pangan",
  contact_person: "Siti",
  phone: "021-1234567",
  address: "Jakarta",
  notes: "Catatan terbaru",
  is_active: true,
};

function renderPage() {
  return render(
    <MemoryRouter>
      <SuppliersPage />
    </MemoryRouter>,
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
  mocks.listSuppliers.mockResolvedValue({
    items: [supplier],
    total: 1,
    limit: 50,
    offset: 0,
  });
  mocks.getSupplier.mockResolvedValue(supplier);
  mocks.upsertSupplier.mockResolvedValue(supplier);
});

describe("SuppliersPage", () => {
  it("menampilkan aksi tulis untuk ADMIN dan hanya baca untuk OWNER", async () => {
    const { rerender } = renderPage();

    expect(await screen.findByRole("button", { name: "Tambah Supplier" })).toBeInTheDocument();
    expect(screen.getAllByRole("button", { name: "Ubah" })).not.toHaveLength(0);

    mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
    rerender(
      <MemoryRouter>
        <SuppliersPage />
      </MemoryRouter>,
    );

    expect(await screen.findByText("Hanya baca")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Tambah Supplier" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Ubah" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Nonaktifkan" })).not.toBeInTheDocument();
  });

  it("mendebounce pencarian, mengirim tiga filter status, dan memakai offset 50", async () => {
    const user = userEvent.setup();
    mocks.listSuppliers
      .mockResolvedValueOnce({ items: [supplier], total: 51, limit: 50, offset: 0 })
      .mockResolvedValue({ items: [supplier], total: 51, limit: 50, offset: 50 });
    renderPage();

    const search = await screen.findByRole("searchbox", { name: "Cari supplier" });
    await user.type(search, "pangan");
    await new Promise((resolve) => window.setTimeout(resolve, 350));
    await waitFor(() => {
      expect(mocks.listSuppliers).toHaveBeenLastCalledWith({
        search: "pangan",
        status: "ACTIVE",
        limit: 50,
        offset: 0,
      });
    });

    await user.selectOptions(screen.getByLabelText("Status"), "INACTIVE");
    await waitFor(() => {
      expect(mocks.listSuppliers).toHaveBeenLastCalledWith({
        search: "pangan",
        status: "INACTIVE",
        limit: 50,
        offset: 0,
      });
    });

    await user.selectOptions(screen.getByLabelText("Status"), "ALL");
    await waitFor(() => {
      expect(mocks.listSuppliers).toHaveBeenLastCalledWith({
        search: "pangan",
        status: "ALL",
        limit: 50,
        offset: 0,
      });
    });
    await user.click(screen.getByRole("button", { name: "Selanjutnya" }));
    await waitFor(() => {
      expect(mocks.listSuppliers).toHaveBeenLastCalledWith({
        search: "pangan",
        status: "ALL",
        limit: 50,
        offset: 50,
      });
    });
  });

  it("memuat data terbaru sebelum menonaktifkan agar tidak menimpa field lain", async () => {
    const user = userEvent.setup();
    const latest = {
      ...supplier,
      contact_person: "Kontak baru",
      phone: "0812-9999-0000",
      address: "Alamat terbaru",
      notes: "Catatan terbaru dari server",
    };
    mocks.getSupplier.mockResolvedValue(latest);
    renderPage();

    await screen.findAllByText("Sumber Pangan");
    await user.click(screen.getAllByRole("button", { name: "Nonaktifkan" })[0]);
    await user.click(screen.getByRole("button", { name: "Ya, nonaktifkan" }));

    await waitFor(() => {
      expect(mocks.getSupplier).toHaveBeenCalledWith(supplier.id);
      expect(mocks.upsertSupplier).toHaveBeenCalledWith({
        id: latest.id,
        name: latest.name,
        contactPerson: latest.contact_person,
        phone: latest.phone,
        address: latest.address,
        notes: latest.notes,
        isActive: false,
      });
    });
  });

  it("mengubah status dari formulir tanpa menimpa data supplier terbaru", async () => {
    const user = userEvent.setup();
    const latest = {
      ...supplier,
      contact_person: "Kontak baru",
      phone: "0812-9999-0000",
      address: "Alamat terbaru",
      notes: "Catatan terbaru",
    };
    mocks.getSupplier
      .mockResolvedValueOnce(supplier)
      .mockResolvedValueOnce(latest);
    renderPage();

    await screen.findAllByText("Sumber Pangan");
    await user.click(screen.getAllByRole("button", { name: "Ubah" })[0]);
    await user.clear(await screen.findByLabelText("Nama Supplier"));
    await user.type(screen.getByLabelText("Nama Supplier"), "Nama diedit");
    await user.selectOptions(screen.getAllByLabelText("Status")[1], "inactive");
    await user.click(screen.getByRole("button", { name: "Simpan Supplier" }));
    await user.click(await screen.findByRole("button", { name: "Ya, nonaktifkan" }));

    await waitFor(() => {
      expect(mocks.upsertSupplier).toHaveBeenCalledWith({
        id: supplier.id,
        name: "Nama diedit",
        contactPerson: latest.contact_person,
        phone: latest.phone,
        address: latest.address,
        notes: latest.notes,
        isActive: false,
      });
    });
  });

  it("menolak akses kasir tanpa memanggil layanan supplier", () => {
    mocks.useAuth.mockReturnValue({ user: { role: "CASHIER" } });
    renderPage();

    expect(screen.getByText(/hanya tersedia untuk OWNER dan ADMIN/)).toBeInTheDocument();
    expect(mocks.listSuppliers).not.toHaveBeenCalled();
  });
});
