import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { CustomersPage } from "./CustomersPage";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  listCustomers: vi.fn(),
  getCustomer: vi.fn(),
  upsertCustomer: vi.fn(),
  addCustomerNote: vi.fn(),
  receivableCustomerGet: vi.fn(),
}));

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/receivableService", () => ({
  receivableCustomerGet: mocks.receivableCustomerGet,
}));
vi.mock("../services/customerService", () => ({
  CustomerServiceError: class CustomerServiceError extends Error {
    code?: string;
    constructor(message: string, code?: string) {
      super(message);
      this.code = code;
    }
  },
  addCustomerNote: mocks.addCustomerNote,
  customerPhoneError: (phone: string) =>
    /^[0-9+().\s-]+$/.test(phone) &&
    phone.replace(/\D/g, "").length >= 9 &&
    phone.replace(/\D/g, "").length <= 15
      ? null
      : "Nomor telepon tidak valid.",
  getCustomer: mocks.getCustomer,
  listCustomers: mocks.listCustomers,
  upsertCustomer: mocks.upsertCustomer,
}));

const customer = {
  id: "customer-1",
  name: "Warung Sari",
  phone: "0812-3456-7890",
  address: "Jakarta",
  category: "GROSIR" as const,
  is_active: true,
};
const note = {
  note: "Ambil beras setiap Senin.",
  created_at: "2026-12-10T03:00:00Z",
  created_by: "Siti Kasir",
};

function renderList() {
  return render(
    <MemoryRouter initialEntries={["/pelanggan"]}>
      <Routes>
        <Route path="/pelanggan" element={<CustomersPage />} />
      </Routes>
    </MemoryRouter>,
  );
}

function renderDetail(role = "ADMIN") {
  mocks.useAuth.mockReturnValue({ user: { role } });
  return render(
    <MemoryRouter initialEntries={["/pelanggan/customer-1"]}>
      <Routes>
        <Route path="/pelanggan/:customerId" element={<CustomersPage />} />
      </Routes>
    </MemoryRouter>,
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
  mocks.listCustomers.mockResolvedValue({
    items: [customer],
    total: 1,
    limit: 50,
    offset: 0,
  });
  mocks.getCustomer.mockResolvedValue({ ...customer, notes: [note] });
  mocks.upsertCustomer.mockResolvedValue(customer);
  mocks.addCustomerNote.mockResolvedValue(note);
  mocks.receivableCustomerGet.mockResolvedValue({
    customerId: "customer-1",
    customerName: "Warung Sari",
    customerPhone: "0812",
    customerCategory: "GROSIR",
    customerIsActive: true,
    outstanding: "0",
    openReceivableCount: 0,
    receivables: [],
    payments: [],
  });
});

describe("CustomersPage", () => {
  it("menampilkan aksi tulis hanya untuk ADMIN dan status hanya untuk OWNER/ADMIN", async () => {
    const { rerender } = renderList();
    expect(await screen.findByRole("button", { name: "Tambah Pelanggan" })).toBeInTheDocument();
    expect(screen.getAllByRole("button", { name: "Ubah" })).not.toHaveLength(0);

    mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
    rerender(
      <MemoryRouter initialEntries={["/pelanggan"]}>
        <Routes>
          <Route path="/pelanggan" element={<CustomersPage />} />
        </Routes>
      </MemoryRouter>,
    );
    expect(await screen.findByText("Hanya baca")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Tambah Pelanggan" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Ubah" })).not.toBeInTheDocument();
    expect(screen.getByLabelText("Status")).toBeInTheDocument();
  });

  it("membatasi kasir ke data aktif tanpa tombol tulis atau filter status", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "CASHIER" } });
    renderList();

    expect(await screen.findAllByText("Warung Sari")).not.toHaveLength(0);
    expect(screen.queryByRole("button", { name: "Tambah Pelanggan" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Ubah" })).not.toBeInTheDocument();
    expect(screen.queryByLabelText("Status")).not.toBeInTheDocument();
    expect(mocks.listCustomers).toHaveBeenCalledWith({
      search: "",
      category: null,
      status: "ACTIVE",
      limit: 50,
      offset: 0,
    });
  });

  it("mencari dan memfilter kategori di server dengan pagination 50 baris", async () => {
    const user = userEvent.setup();
    mocks.listCustomers
      .mockResolvedValueOnce({ items: [customer], total: 51, limit: 50, offset: 0 })
      .mockResolvedValue({ items: [customer], total: 51, limit: 50, offset: 50 });
    renderList();

    await user.type(
      await screen.findByRole("searchbox", { name: "Cari pelanggan" }),
      "warung",
    );
    await new Promise((resolve) => window.setTimeout(resolve, 350));
    await waitFor(() => {
      expect(mocks.listCustomers).toHaveBeenLastCalledWith({
        search: "warung",
        category: null,
        status: "ACTIVE",
        limit: 50,
        offset: 0,
      });
    });

    await user.click(screen.getByRole("button", { name: "LANGGANAN" }));
    await waitFor(() => {
      expect(mocks.listCustomers).toHaveBeenLastCalledWith({
        search: "warung",
        category: "LANGGANAN",
        status: "ACTIVE",
        limit: 50,
        offset: 0,
      });
    });
    await user.click(screen.getByRole("button", { name: "Selanjutnya" }));
    await waitFor(() => {
      expect(mocks.listCustomers).toHaveBeenLastCalledWith({
        search: "warung",
        category: "LANGGANAN",
        status: "ACTIVE",
        limit: 50,
        offset: 50,
      });
    });
  });

  it("meneruskan tiga filter status untuk OWNER dan ADMIN", async () => {
    const user = userEvent.setup();
    mocks.listCustomers.mockResolvedValue({
      items: [customer],
      total: 1,
      limit: 50,
      offset: 0,
    });
    renderList();

    await screen.findAllByText("Warung Sari");
    const statusSelect = screen.getByLabelText("Status");

    await user.selectOptions(statusSelect, "INACTIVE");
    await waitFor(() => {
      expect(mocks.listCustomers).toHaveBeenLastCalledWith({
        search: "",
        category: null,
        status: "INACTIVE",
        limit: 50,
        offset: 0,
      });
    });

    await user.selectOptions(statusSelect, "ALL");
    await waitFor(() => {
      expect(mocks.listCustomers).toHaveBeenLastCalledWith({
        search: "",
        category: null,
        status: "ALL",
        limit: 50,
        offset: 0,
      });
    });
  });

  it("memuat data terbaru sebelum mengubah status pelanggan", async () => {
    const user = userEvent.setup();
    const latest = {
      ...customer,
      phone: "+62 812-2222-0000",
      address: "Alamat terkini",
      category: "LANGGANAN" as const,
    };
    mocks.getCustomer.mockResolvedValue({ ...latest, notes: [] });
    renderList();

    await screen.findAllByText("Warung Sari");
    await user.click(screen.getAllByRole("button", { name: "Nonaktifkan" })[0]);
    await user.click(screen.getByRole("button", { name: "Ya, nonaktifkan" }));

    await waitFor(() => {
      expect(mocks.getCustomer).toHaveBeenCalledWith(customer.id);
      expect(mocks.upsertCustomer).toHaveBeenCalledWith({
        id: latest.id,
        name: latest.name,
        phone: latest.phone,
        address: latest.address,
        category: latest.category,
        isActive: false,
      });
    });
  });

  it("mengubah status dari formulir tanpa menimpa data pelanggan terbaru", async () => {
    const user = userEvent.setup();
    const latest = {
      ...customer,
      phone: "+62 812-2222-0000",
      address: "Alamat terkini",
      category: "LANGGANAN" as const,
      notes: [],
    };
    mocks.getCustomer
      .mockResolvedValueOnce({ ...customer, notes: [note] })
      .mockResolvedValueOnce(latest);
    renderList();

    await screen.findAllByText("Warung Sari");
    await user.click(screen.getAllByRole("button", { name: "Ubah" })[0]);
    await user.clear(await screen.findByLabelText("Nama Pelanggan"));
    await user.type(screen.getByLabelText("Nama Pelanggan"), "Nama diedit");
    await user.selectOptions(screen.getAllByLabelText("Status")[1], "inactive");
    await user.click(screen.getByRole("button", { name: "Simpan Pelanggan" }));
    await user.click(await screen.findByRole("button", { name: "Ya, nonaktifkan" }));

    await waitFor(() => {
      expect(mocks.upsertCustomer).toHaveBeenCalledWith({
        id: customer.id,
        name: "Nama diedit",
        phone: latest.phone,
        address: latest.address,
        category: latest.category,
        isActive: false,
      });
    });
  });

  it("mengizinkan kasir menambah catatan pelanggan aktif dan memuat ulang detail", async () => {
    const user = userEvent.setup();
    mocks.getCustomer
      .mockResolvedValueOnce({ ...customer, notes: [note] })
      .mockResolvedValue({ ...customer, notes: [note, { ...note, note: "Pembelian rutin." }] });
    renderDetail("CASHIER");

    expect(await screen.findByText("Siti Kasir · 10-12-2026, 10:00 WIB")).toBeInTheDocument();
    const textbox = screen.getByLabelText("Tambah Catatan");
    await user.type(textbox, "Pembelian rutin.");
    expect(screen.getByText("16/1000")).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Simpan Catatan" }));

    await waitFor(() => {
      expect(mocks.addCustomerNote).toHaveBeenCalledWith(customer.id, "Pembelian rutin.");
      expect(mocks.getCustomer).toHaveBeenCalledTimes(2);
    });
    expect(await screen.findByText("Catatan berhasil disimpan.")).toBeInTheDocument();
  });

  it("menyembunyikan tambah catatan untuk OWNER dan pelanggan nonaktif; membatasi 1000 karakter", async () => {
    const owner = renderDetail("OWNER");
    expect(await screen.findByText("Hanya baca")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Simpan Catatan" })).not.toBeInTheDocument();
    owner.unmount();

    mocks.getCustomer.mockResolvedValue({
      ...customer,
      is_active: false,
      notes: [],
    });
    renderDetail("ADMIN");
    expect(await screen.findByText(/Catatan baru hanya dapat/)).toBeInTheDocument();
    expect(screen.queryByLabelText("Tambah Catatan")).not.toBeInTheDocument();
  });

  it("menyembunyikan tab harga khusus dan riwayat dari kasir", async () => {
    renderDetail("CASHIER");

    expect(await screen.findByRole("heading", { name: "Catatan" })).toBeInTheDocument();
    expect(screen.queryByRole("tab", { name: "Harga Khusus" })).not.toBeInTheDocument();
    expect(
      screen.queryByRole("tab", { name: "Riwayat Harga Khusus" }),
    ).not.toBeInTheDocument();
  });

  it("menampilkan baris piutang di detail pelanggan hanya bila saldo > 0", async () => {
    mocks.receivableCustomerGet.mockResolvedValueOnce({
      customerId: "customer-1",
      customerName: "Warung Sari",
      customerPhone: "0812",
      customerCategory: "GROSIR",
      customerIsActive: true,
      outstanding: "15000",
      openReceivableCount: 1,
      receivables: [],
      payments: [],
    });
    const first = renderDetail("CASHIER");
    const link = await screen.findByRole("link", {
      name: /Piutang Rp15\.000 — Lihat/,
    });
    expect(link).toHaveAttribute("href", "/piutang/customer-1");
    first.unmount();

    const second = renderDetail("OWNER");
    await screen.findByText("Hanya baca");
    await waitFor(() =>
      expect(mocks.receivableCustomerGet).toHaveBeenCalledTimes(2),
    );
    expect(screen.queryByRole("link", { name: /Piutang Rp/ })).not.toBeInTheDocument();
    second.unmount();
  });

  it("kegagalan memuat piutang tidak merusak halaman detail pelanggan", async () => {
    mocks.receivableCustomerGet.mockRejectedValueOnce(new Error("RPC gagal."));
    renderDetail("ADMIN");
    expect(await screen.findByText("Siti Kasir · 10-12-2026, 10:00 WIB")).toBeInTheDocument();
    expect(screen.queryByRole("link", { name: /Piutang Rp/ })).not.toBeInTheDocument();
  });

  it("menonaktifkan tombol catatan ketika jumlah karakter melebihi 1000", async () => {
    renderDetail("CASHIER");
    const textarea = await screen.findByLabelText("Tambah Catatan");
    fireEvent.change(textarea, { target: { value: "x".repeat(1001) } });

    expect(screen.getByText("1001/1000")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Simpan Catatan" })).toBeDisabled();
  });
});
