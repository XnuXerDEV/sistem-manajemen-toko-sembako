import { lazy, Suspense, useEffect, useState, type FormEvent } from "react";
import { ArrowLeft, ChevronLeft, ChevronRight, Eye, Pencil, Plus } from "lucide-react";
import { Link, useNavigate, useParams } from "react-router-dom";
import { useAuth } from "../auth/useAuth";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Modal } from "../components/ui/Modal";
import { SelectField, TextareaField, TextField } from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  addCustomerNote,
  customerPhoneError,
  getCustomer,
  listCustomers,
  CustomerServiceError,
  upsertCustomer,
  type Customer,
  type CustomerCategory,
  type CustomerDetail,
  type CustomerStatus,
} from "../services/customerService";
import { formatDateTimeWIB } from "../utils/formatters";
const CustomerReceivableLink = lazy(async () => ({
  default: (await import("../components/CustomerReceivableLink"))
    .CustomerReceivableLink,
}));

const PAGE_SIZE = 50;
const CATEGORIES: CustomerCategory[] = ["UMUM", "LANGGANAN", "GROSIR"];
const CustomerSpecialPricingPanel = lazy(async () => ({
  default: (await import("./CustomerSpecialPricePanels"))
    .CustomerSpecialPricingPanel,
}));

function isCustomerCategory(value: string): value is CustomerCategory {
  return CATEGORIES.some((category) => category === value);
}

function errorMessage(error: unknown, fallback: string): string {
  return error instanceof CustomerServiceError ? error.message : fallback;
}

function CustomerEditor({
  open,
  customer,
  onClose,
  onSaved,
}: {
  open: boolean;
  customer: Customer | null;
  onClose: () => void;
  onSaved: () => void;
}) {
  const [name, setName] = useState("");
  const [phone, setPhone] = useState("");
  const [address, setAddress] = useState("");
  const [category, setCategory] = useState<CustomerCategory>("UMUM");
  const [isActive, setIsActive] = useState(true);
  const [confirmDeactivation, setConfirmDeactivation] = useState(false);
  const [phoneError, setPhoneError] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    if (!open) return;
    setName(customer?.name ?? "");
    setPhone(customer?.phone ?? "");
    setAddress(customer?.address ?? "");
    setCategory(customer?.category ?? "UMUM");
    setIsActive(customer?.is_active ?? true);
    setConfirmDeactivation(false);
    setPhoneError(null);
    setError(null);
  }, [customer, open]);

  const save = async () => {
    const invalidPhone = customerPhoneError(phone);
    if (invalidPhone) {
      setPhoneError(invalidPhone);
      return;
    }
    setPhoneError(null);
    setError(null);
    setSaving(true);
    try {
      const current = customer ? await getCustomer(customer.id) : null;
      const latestUnlessEdited = (
        value: string,
        original: string | null,
        latest: string | null,
      ) => current && value === (original ?? "")
        ? latest ?? ""
        : value;
      await upsertCustomer({
        id: customer?.id,
        name: latestUnlessEdited(name, customer?.name ?? null, current?.name ?? null),
        phone: latestUnlessEdited(phone, customer?.phone ?? null, current?.phone ?? null),
        address: latestUnlessEdited(
          address,
          customer?.address ?? null,
          current?.address ?? null,
        ),
        category:
          current && category === customer?.category
            ? current.category
            : category,
        isActive:
          current && isActive === customer?.is_active
            ? current.is_active
            : isActive,
      });
      onSaved();
    } catch (saveError) {
      setError(errorMessage(saveError, "Gagal menyimpan pelanggan."));
    } finally {
      setSaving(false);
    }
  };

  const submit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const invalidPhone = customerPhoneError(phone);
    if (invalidPhone) {
      setPhoneError(invalidPhone);
      return;
    }
    if (customer?.is_active && !isActive) {
      setConfirmDeactivation(true);
      return;
    }
    void save();
  };

  return (
    <Modal
      open={open}
      onClose={() => {
        if (!saving) onClose();
      }}
      title={
        confirmDeactivation
          ? "Nonaktifkan pelanggan?"
          : customer
            ? "Ubah Pelanggan"
            : "Tambah Pelanggan"
      }
      description={
        confirmDeactivation
          ? "Konfirmasi perubahan status pelanggan."
          : "Nama dan nomor telepon wajib diisi. Format telepon: 08xx atau +62xx."
      }
      variant={confirmDeactivation ? "warning" : "standard"}
    >
      {confirmDeactivation ? (
        <div className="space-y-4">
          <p className="text-sm text-on-surface-variant">
            Informasi yang tidak diubah akan dimuat ulang sebelum status disimpan.
          </p>
          {error ? (
            <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
              {error}
            </p>
          ) : null}
          <div className="flex justify-end gap-3">
            <Button
              type="button"
              variant="outlined"
              disabled={saving}
              onClick={() => setConfirmDeactivation(false)}
            >
              Kembali
            </Button>
            <Button
              type="button"
              variant="danger"
              disabled={saving}
              onClick={() => void save()}
            >
              {saving ? "Menyimpan..." : "Ya, nonaktifkan"}
            </Button>
          </div>
        </div>
      ) : (
      <form onSubmit={submit} className="space-y-4">
        {error ? (
          <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
            {error}
          </p>
        ) : null}
        <TextField
          label="Nama Pelanggan"
          value={name}
          required
          autoFocus
          onChange={(event) => setName(event.target.value)}
        />
        <TextField
          label="Nomor Telepon"
          type="tel"
          inputMode="tel"
          value={phone}
          required
          error={phoneError ?? undefined}
          helperText="Format 08xx atau +62xx; boleh memakai spasi, titik, tanda kurung, atau tanda hubung."
          onChange={(event) => {
            setPhone(event.target.value);
            if (phoneError) setPhoneError(null);
          }}
        />
        <TextField
          label="Alamat"
          value={address}
          onChange={(event) => setAddress(event.target.value)}
        />
        <SelectField
          label="Kategori"
          value={category}
          onChange={(event) => {
            if (isCustomerCategory(event.target.value)) {
              setCategory(event.target.value);
            }
          }}
        >
          <option value="UMUM">UMUM</option>
          <option value="LANGGANAN">LANGGANAN</option>
          <option value="GROSIR">GROSIR</option>
        </SelectField>
        {customer ? (
          <SelectField
            label="Status"
            value={isActive ? "active" : "inactive"}
            onChange={(event) => setIsActive(event.target.value === "active")}
          >
            <option value="active">Aktif</option>
            <option value="inactive">Nonaktif</option>
          </SelectField>
        ) : null}
        <div className="flex justify-end gap-3">
          <Button
            type="button"
            variant="outlined"
            disabled={saving}
            onClick={onClose}
          >
            Batal
          </Button>
          <Button type="submit" disabled={saving}>
            {saving ? "Menyimpan..." : "Simpan Pelanggan"}
          </Button>
        </div>
      </form>
      )}
    </Modal>
  );
}

function CustomerStatusDialog({
  customer,
  onClose,
  onConfirm,
}: {
  customer: Customer | null;
  onClose: () => void;
  onConfirm: () => Promise<void>;
}) {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    setBusy(false);
    setError(null);
  }, [customer]);

  const confirm = async () => {
    setBusy(true);
    setError(null);
    try {
      await onConfirm();
    } catch (saveError) {
      setError(errorMessage(saveError, "Gagal mengubah status pelanggan."));
    } finally {
      setBusy(false);
    }
  };

  const activate = customer ? !customer.is_active : false;
  return (
    <Modal
      open={customer !== null}
      onClose={() => {
        if (!busy) onClose();
      }}
      title={`${activate ? "Aktifkan" : "Nonaktifkan"} pelanggan?`}
      description="Konfirmasi perubahan status pelanggan."
      variant="warning"
    >
      <div className="space-y-4">
        <p className="text-sm text-on-surface-variant">{customer?.name}</p>
        {error ? (
          <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
            {error}
          </p>
        ) : null}
        <div className="flex justify-end gap-3">
          <Button type="button" variant="outlined" disabled={busy} onClick={onClose}>
            Batal
          </Button>
          <Button
            type="button"
            variant={activate ? "primary" : "danger"}
            disabled={busy}
            onClick={() => void confirm()}
          >
            {busy ? "Menyimpan..." : `Ya, ${activate ? "aktifkan" : "nonaktifkan"}`}
          </Button>
        </div>
      </div>
    </Modal>
  );
}

function CustomerActions({
  customer,
  canWrite,
  onEdit,
  onStatus,
}: {
  customer: Customer;
  canWrite: boolean;
  onEdit: () => void;
  onStatus: () => void;
}) {
  return (
    <div className="flex flex-wrap gap-2">
      <Link
        to={`/pelanggan/${customer.id}`}
        className="inline-flex min-h-11 items-center justify-center gap-2 rounded-sm border border-outline-variant bg-surface-container-lowest px-3 font-semibold text-on-surface hover:bg-surface-container-low"
      >
        <Eye aria-hidden="true" size={17} />
        Detail
      </Link>
      {canWrite ? (
        <>
          <Button
            variant="tonal"
            icon={<Pencil aria-hidden="true" size={17} />}
            onClick={onEdit}
          >
            Ubah
          </Button>
          <Button
            variant={customer.is_active ? "danger" : "outlined"}
            onClick={onStatus}
          >
            {customer.is_active ? "Nonaktifkan" : "Aktifkan"}
          </Button>
        </>
      ) : null}
    </div>
  );
}

function CustomerListPage() {
  const { user } = useAuth();
  const canWrite = user?.role === "ADMIN";
  const canSeeInactive = user?.role === "ADMIN" || user?.role === "OWNER";
  const [items, setItems] = useState<Customer[]>([]);
  const [total, setTotal] = useState(0);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [search, setSearch] = useState("");
  const [debouncedSearch, setDebouncedSearch] = useState("");
  const [category, setCategory] = useState<CustomerCategory | null>(null);
  const [status, setStatus] = useState<CustomerStatus>("ACTIVE");
  const [offset, setOffset] = useState(0);
  const [reload, setReload] = useState(0);
  const [editorOpen, setEditorOpen] = useState(false);
  const [editing, setEditing] = useState<Customer | null>(null);
  const [statusTarget, setStatusTarget] = useState<Customer | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [actionError, setActionError] = useState<string | null>(null);

  useEffect(() => {
    const timer = window.setTimeout(
      () => setDebouncedSearch(search.trim()),
      300,
    );
    return () => window.clearTimeout(timer);
  }, [search]);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void listCustomers({
      search: debouncedSearch,
      category,
      status: canSeeInactive ? status : "ACTIVE",
      limit: PAGE_SIZE,
      offset,
    })
      .then((page) => {
        if (!active) return;
        setItems(page.items);
        setTotal(page.total);
      })
      .catch((loadError: unknown) => {
        if (active) {
          setError(errorMessage(loadError, "Gagal memuat daftar pelanggan."));
        }
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [canSeeInactive, category, debouncedSearch, offset, reload, status]);

  const openNew = () => {
    setEditing(null);
    setActionError(null);
    setEditorOpen(true);
  };

  const openEdit = async (customerId: string) => {
    setActionError(null);
    try {
      setEditing(await getCustomer(customerId));
      setEditorOpen(true);
    } catch (loadError) {
      setActionError(errorMessage(loadError, "Gagal memuat pelanggan."));
    }
  };

  const saveStatus = async () => {
    if (!statusTarget) return;
    const current = await getCustomer(statusTarget.id);
    await upsertCustomer({
      id: current.id,
      name: current.name,
      phone: current.phone,
      address: current.address ?? "",
      category: current.category,
      isActive: !statusTarget.is_active,
    });
    setStatusTarget(null);
    setOffset(0);
    setNotice(
      `${current.name} ${statusTarget.is_active ? "dinonaktifkan" : "diaktifkan"}.`,
    );
    setReload((value) => value + 1);
  };

  return (
    <section className="space-y-5" aria-labelledby="customers-title">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div className="flex items-center gap-3">
          <h1 id="customers-title" className="text-xl font-semibold text-on-surface">
            Daftar Pelanggan
          </h1>
          {user?.role === "OWNER" ? (
            <StatusBadge kind="neutral">Hanya baca</StatusBadge>
          ) : null}
        </div>
        {canWrite ? (
          <Button icon={<Plus aria-hidden="true" size={18} />} onClick={openNew}>
            Tambah Pelanggan
          </Button>
        ) : null}
      </div>

      <TextField
        label="Cari pelanggan"
        type="search"
        value={search}
        placeholder="Cari nama atau nomor telepon"
        onChange={(event) => {
          setSearch(event.target.value);
          setOffset(0);
        }}
      />

      <div className="flex gap-2 overflow-x-auto pb-1" role="group" aria-label="Filter kategori pelanggan">
        <Button
          variant={category === null ? "primary" : "outlined"}
          aria-pressed={category === null}
          onClick={() => {
            setCategory(null);
            setOffset(0);
          }}
        >
          Semua
        </Button>
        {CATEGORIES.map((item) => (
          <Button
            key={item}
            variant={category === item ? "primary" : "outlined"}
            aria-pressed={category === item}
            onClick={() => {
              setCategory(item);
              setOffset(0);
            }}
          >
            {item}
          </Button>
        ))}
      </div>

      {canSeeInactive ? (
        <SelectField
          label="Status"
          value={status}
          className="sm:max-w-52"
          onChange={(event) => {
            setStatus(event.target.value as CustomerStatus);
            setOffset(0);
          }}
        >
          <option value="ACTIVE">Aktif</option>
          <option value="INACTIVE">Nonaktif</option>
          <option value="ALL">Semua status</option>
        </SelectField>
      ) : null}

      {actionError ? (
        <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
          {actionError}
        </p>
      ) : null}
      {notice ? (
        <p role="status" className="rounded-sm bg-success-container p-3 text-sm text-on-success-container">
          {notice}
        </p>
      ) : null}

      {loading ? (
        <div role="status" aria-label="Memuat pelanggan" className="space-y-3">
          <Skeleton className="h-14 w-full" />
          <Skeleton className="h-24 w-full" />
          <Skeleton className="h-24 w-full" />
        </div>
      ) : error ? (
        <ErrorState
          description={error}
          onRetry={() => setReload((value) => value + 1)}
        />
      ) : items.length === 0 ? (
        <Card>
          <EmptyState
            title="Pelanggan tidak ditemukan"
            description={
              debouncedSearch
                ? "Coba kata pencarian lain."
                : "Belum ada pelanggan untuk filter yang dipilih."
            }
            action={canWrite ? <Button onClick={openNew}>Tambah Pelanggan</Button> : null}
          />
        </Card>
      ) : (
        <>
          <div className="hidden overflow-x-auto rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
            <table className="w-full border-collapse text-left text-sm">
              <thead className="bg-surface-container-low text-on-surface-variant">
                <tr>
                  <th scope="col" className="px-4 py-3 font-medium">Nama</th>
                  <th scope="col" className="px-4 py-3 font-medium">Telepon</th>
                  <th scope="col" className="px-4 py-3 font-medium">Kategori</th>
                  <th scope="col" className="px-4 py-3 font-medium">Status</th>
                  <th scope="col" className="px-4 py-3 text-right font-medium">Aksi</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-outline-variant">
                {items.map((customer) => (
                  <tr key={customer.id}>
                    <td className="px-4 py-3 font-medium">{customer.name}</td>
                    <td className="px-4 py-3 tabular-nums">{customer.phone}</td>
                    <td className="px-4 py-3">{customer.category}</td>
                    <td className="px-4 py-3">
                      <StatusBadge kind={customer.is_active ? "success" : "neutral"}>
                        {customer.is_active ? "Aktif" : "Nonaktif"}
                      </StatusBadge>
                    </td>
                    <td className="px-4 py-2">
                      <div className="flex justify-end">
                        <CustomerActions
                          customer={customer}
                          canWrite={canWrite}
                          onEdit={() => void openEdit(customer.id)}
                          onStatus={() => setStatusTarget(customer)}
                        />
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <div className="space-y-3 lg:hidden">
            {items.map((customer) => (
              <Card key={customer.id} className="space-y-3 p-4">
                <div className="flex items-start justify-between gap-3">
                  <div className="min-w-0">
                    <h2 className="truncate font-semibold text-on-surface">{customer.name}</h2>
                    <p className="mt-1 text-sm text-on-surface-variant tabular-nums">{customer.phone}</p>
                  </div>
                  <StatusBadge kind="neutral">{customer.category}</StatusBadge>
                </div>
                <StatusBadge kind={customer.is_active ? "success" : "neutral"}>
                  {customer.is_active ? "Aktif" : "Nonaktif"}
                </StatusBadge>
                <CustomerActions
                  customer={customer}
                  canWrite={canWrite}
                  onEdit={() => void openEdit(customer.id)}
                  onStatus={() => setStatusTarget(customer)}
                />
              </Card>
            ))}
          </div>
          <div className="flex flex-wrap items-center justify-between gap-3">
            <p className="text-sm text-on-surface-variant">
              Menampilkan {offset + 1}–{offset + items.length} dari {total} pelanggan
            </p>
            <div className="flex gap-2">
              <Button
                variant="outlined"
                icon={<ChevronLeft aria-hidden="true" size={17} />}
                disabled={offset === 0}
                onClick={() => setOffset((value) => Math.max(0, value - PAGE_SIZE))}
              >
                Sebelumnya
              </Button>
              <Button
                variant="outlined"
                icon={<ChevronRight aria-hidden="true" size={17} />}
                disabled={offset + items.length >= total}
                onClick={() => setOffset((value) => value + PAGE_SIZE)}
              >
                Selanjutnya
              </Button>
            </div>
          </div>
        </>
      )}

      <CustomerEditor
        open={editorOpen}
        customer={editing}
        onClose={() => setEditorOpen(false)}
        onSaved={() => {
          setEditorOpen(false);
          setOffset(0);
          setNotice(editing ? "Pelanggan berhasil diperbarui." : "Pelanggan berhasil ditambahkan.");
          setReload((value) => value + 1);
        }}
      />
      <CustomerStatusDialog
        customer={statusTarget}
        onClose={() => setStatusTarget(null)}
        onConfirm={saveStatus}
      />
    </section>
  );
}

function CustomerDetailPage({ customerId }: { customerId: string }) {
  const navigate = useNavigate();
  const { user } = useAuth();
  const canWrite = user?.role === "ADMIN";
  const canAddNote = user?.role === "ADMIN" || user?.role === "CASHIER";
  const canSeeSpecialPrices = user?.role === "OWNER" || user?.role === "ADMIN";
  const [customer, setCustomer] = useState<CustomerDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [reload, setReload] = useState(0);
  const [editorOpen, setEditorOpen] = useState(false);
  const [editing, setEditing] = useState<Customer | null>(null);
  const [note, setNote] = useState("");
  const [noteError, setNoteError] = useState<string | null>(null);
  const [noteNotice, setNoteNotice] = useState<string | null>(null);
  const [savingNote, setSavingNote] = useState(false);
  const [detailTab, setDetailTab] = useState<"notes" | "prices" | "history">("notes");
  const noteLength = Array.from(note).length;

  useEffect(() => {
    let active = true;
    setLoading(true);
    setError(null);
    void getCustomer(customerId)
      .then((result) => {
        if (active) setCustomer(result);
      })
      .catch((loadError: unknown) => {
        if (active) setError(errorMessage(loadError, "Gagal memuat detail pelanggan."));
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [customerId, reload]);

  const openEdit = async () => {
    try {
      const current = await getCustomer(customerId);
      setEditing(current);
      setEditorOpen(true);
    } catch (loadError) {
      setError(errorMessage(loadError, "Gagal memuat pelanggan."));
    }
  };

  const saveNote = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setNoteError(null);
    setNoteNotice(null);
    if (!customer || !customer.is_active || !canAddNote) return;
    if (note.trim().length === 0 || noteLength > 1000) {
      setNoteError("Catatan wajib diisi dan maksimal 1000 karakter.");
      return;
    }
    setSavingNote(true);
    try {
      await addCustomerNote(customer.id, note);
      setNote("");
      setNoteNotice("Catatan berhasil disimpan.");
      setReload((value) => value + 1);
    } catch (saveError) {
      setNoteError(errorMessage(saveError, "Gagal menyimpan catatan pelanggan."));
    } finally {
      setSavingNote(false);
    }
  };

  if (loading) {
    return (
      <div role="status" aria-label="Memuat detail pelanggan" className="space-y-3">
        <Skeleton className="h-14 w-full" />
        <Skeleton className="h-48 w-full" />
      </div>
    );
  }
  if (error && !customer) {
    return (
      <ErrorState
        description={error}
        onRetry={() => setReload((value) => value + 1)}
      />
    );
  }
  if (!customer) return null;

  return (
    <section className="space-y-5" aria-labelledby="customer-detail-title">
      {error ? (
        <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
          {error}
        </p>
      ) : null}
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div className="flex items-center gap-3">
          <Button
            variant="outlined"
            icon={<ArrowLeft aria-hidden="true" size={17} />}
            onClick={() => navigate("/pelanggan")}
          >
            Kembali
          </Button>
          <div>
            <h1 id="customer-detail-title" className="text-xl font-semibold text-on-surface">
              {customer.name}
            </h1>
            <p className="mt-1 text-sm text-on-surface-variant tabular-nums">
              {customer.phone} · {customer.category}
            </p>
          </div>
        </div>
        <div className="flex items-center gap-2">
          <StatusBadge kind={customer.is_active ? "success" : "neutral"}>
            {customer.is_active ? "Aktif" : "Nonaktif"}
          </StatusBadge>
          {canWrite ? (
            <Button
              variant="tonal"
              icon={<Pencil aria-hidden="true" size={17} />}
              onClick={() => void openEdit()}
            >
              Ubah Pelanggan
            </Button>
          ) : user?.role === "OWNER" ? (
            <StatusBadge kind="neutral">Hanya baca</StatusBadge>
          ) : null}
        </div>
      </div>

      <Suspense fallback={null}>
        <CustomerReceivableLink customerId={customer.id} />
      </Suspense>

      <Card className="p-4 sm:p-5">
        <dl className="grid gap-3 sm:grid-cols-2">
          <div>
            <dt className="text-sm text-on-surface-variant">Alamat</dt>
            <dd className="mt-1 font-medium">{customer.address || "—"}</dd>
          </div>
          <div>
            <dt className="text-sm text-on-surface-variant">Kategori</dt>
            <dd className="mt-1 font-medium">{customer.category}</dd>
          </div>
        </dl>
      </Card>

      {canSeeSpecialPrices ? (
        <div
          role="tablist"
          aria-label="Detail pelanggan"
          className="flex gap-2 overflow-x-auto border-b border-outline-variant"
        >
          {([
            ["notes", "Catatan"],
            ["prices", "Harga Khusus"],
            ["history", "Riwayat Harga Khusus"],
          ] as const).map(([value, label]) => (
            <button
              key={value}
              type="button"
              role="tab"
              aria-selected={detailTab === value}
              onClick={() => setDetailTab(value)}
              className={`min-h-11 shrink-0 border-b-2 px-3 text-sm font-semibold ${detailTab === value ? "border-primary text-primary" : "border-transparent text-on-surface-variant"}`}
            >
              {label}
            </button>
          ))}
        </div>
      ) : null}

      {detailTab === "notes" ? (
      <section className="space-y-3" aria-labelledby="customer-notes-title">
        <h2 id="customer-notes-title" className="text-lg font-semibold text-on-surface">
          Catatan
        </h2>
        {noteNotice ? (
          <p role="status" className="rounded-sm bg-success-container p-3 text-sm text-on-success-container">
            {noteNotice}
          </p>
        ) : null}
        {customer.is_active && canAddNote ? (
          <Card className="p-4">
            <form onSubmit={saveNote} className="space-y-3">
              <TextareaField
                label="Tambah Catatan"
                value={note}
                rows={3}
                placeholder="Catatan ini tidak dapat diubah atau dihapus setelah disimpan."
                required
                onChange={(event) => {
                  setNote(event.target.value);
                  setNoteError(null);
                }}
              />
              {noteError ? (
                <p role="alert" className="text-sm text-error">{noteError}</p>
              ) : null}
              <div className="flex flex-wrap items-center justify-between gap-3">
                <p aria-live="polite" className="text-sm tabular-nums text-on-surface-variant">
                  {noteLength}/1000
                </p>
                <Button
                  type="submit"
                  disabled={
                    savingNote ||
                    note.trim().length === 0 ||
                    noteLength > 1000
                  }
                >
                  {savingNote ? "Menyimpan..." : "Simpan Catatan"}
                </Button>
              </div>
            </form>
          </Card>
        ) : !customer.is_active ? (
          <p className="rounded-sm bg-surface-container-low p-3 text-sm text-on-surface-variant">
            Catatan baru hanya dapat ditambahkan ke pelanggan aktif.
          </p>
        ) : null}

        {customer.notes.length === 0 ? (
          <Card>
            <EmptyState
              title="Belum ada catatan"
              description="Catatan aktivitas pelanggan akan tampil di sini."
            />
          </Card>
        ) : (
          <div className="space-y-3">
            {customer.notes.map((item, index) => (
              <Card key={`${item.created_at}:${index}`} className="p-4">
                <p className="text-sm text-on-surface-variant">
                  {item.created_by} · {formatDateTimeWIB(item.created_at)}
                </p>
                <p className="mt-2 whitespace-pre-wrap text-on-surface">{item.note}</p>
              </Card>
            ))}
            {customer.notes.length === 50 ? (
              <p className="text-sm text-on-surface-variant">
                Menampilkan 50 catatan terbaru. Catatan sebelumnya tidak dimuat.
              </p>
            ) : null}
          </div>
        )}
      </section>
      ) : null}
      {canSeeSpecialPrices &&
      (detailTab === "prices" || detailTab === "history") ? (
        <section
          role="tabpanel"
          aria-label={detailTab === "prices" ? "Harga Khusus" : "Riwayat Harga Khusus"}
        >
          <Suspense fallback={<div role="status" aria-label="Memuat harga khusus" className="space-y-3"><Skeleton className="h-14 w-full" /><Skeleton className="h-28 w-full" /></div>}>
            <CustomerSpecialPricingPanel
              customerId={customer.id}
              customerActive={customer.is_active}
              canWrite={canWrite}
              activeTab={detailTab}
            />
          </Suspense>
        </section>
      ) : null}

      <CustomerEditor
        open={editorOpen}
        customer={editing}
        onClose={() => setEditorOpen(false)}
        onSaved={() => {
          setEditorOpen(false);
          setReload((value) => value + 1);
        }}
      />
    </section>
  );
}

export function CustomersPage() {
  const { customerId } = useParams();
  return customerId
    ? <CustomerDetailPage customerId={customerId} />
    : <CustomerListPage />;
}
