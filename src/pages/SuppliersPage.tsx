import { useEffect, useState, type FormEvent } from "react";
import { ArrowLeft, ChevronLeft, ChevronRight, Eye, Pencil, Plus } from "lucide-react";
import { Link, useNavigate, useParams } from "react-router-dom";
import { useAuth } from "../auth/useAuth";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Modal } from "../components/ui/Modal";
import {
  SelectField,
  TextareaField,
  TextField,
} from "../components/ui/FormFields";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  getSupplier,
  listSuppliers,
  SupplierServiceError,
  upsertSupplier,
  type Supplier,
  type SupplierStatus,
} from "../services/supplierService";

const PAGE_SIZE = 50;

function errorMessage(error: unknown, fallback: string): string {
  return error instanceof SupplierServiceError ? error.message : fallback;
}

function SupplierEditor({
  open,
  supplier,
  onClose,
  onSaved,
}: {
  open: boolean;
  supplier: Supplier | null;
  onClose: () => void;
  onSaved: () => void;
}) {
  const [name, setName] = useState("");
  const [contactPerson, setContactPerson] = useState("");
  const [phone, setPhone] = useState("");
  const [address, setAddress] = useState("");
  const [notes, setNotes] = useState("");
  const [isActive, setIsActive] = useState(true);
  const [confirmDeactivation, setConfirmDeactivation] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    if (!open) return;
    setName(supplier?.name ?? "");
    setContactPerson(supplier?.contact_person ?? "");
    setPhone(supplier?.phone ?? "");
    setAddress(supplier?.address ?? "");
    setNotes(supplier?.notes ?? "");
    setIsActive(supplier?.is_active ?? true);
    setConfirmDeactivation(false);
    setError(null);
  }, [open, supplier]);

  const save = async () => {
    setError(null);
    setSaving(true);
    try {
      const current = supplier ? await getSupplier(supplier.id) : null;
      const latestUnlessEdited = (
        value: string,
        original: string | null,
        latest: string | null,
      ) => current && value === (original ?? "")
        ? latest ?? ""
        : value;
      await upsertSupplier({
        id: supplier?.id,
        name: latestUnlessEdited(name, supplier?.name ?? null, current?.name ?? null),
        contactPerson: latestUnlessEdited(
          contactPerson,
          supplier?.contact_person ?? null,
          current?.contact_person ?? null,
        ),
        phone: latestUnlessEdited(phone, supplier?.phone ?? null, current?.phone ?? null),
        address: latestUnlessEdited(address, supplier?.address ?? null, current?.address ?? null),
        notes: latestUnlessEdited(notes, supplier?.notes ?? null, current?.notes ?? null),
        isActive:
          current && isActive === supplier?.is_active
            ? current.is_active
            : isActive,
      });
      onSaved();
    } catch (saveError) {
      setError(errorMessage(saveError, "Gagal menyimpan supplier."));
    } finally {
      setSaving(false);
    }
  };

  const submit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (supplier?.is_active && !isActive) {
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
          ? "Nonaktifkan supplier?"
          : supplier
            ? "Ubah Supplier"
            : "Tambah Supplier"
      }
      description={
        confirmDeactivation
          ? "Konfirmasi perubahan status supplier."
          : "Simpan informasi kontak supplier yang terbaru."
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
          label="Nama Supplier"
          value={name}
          required
          autoFocus
          onChange={(event) => setName(event.target.value)}
        />
        <TextField
          label="Nama Kontak"
          value={contactPerson}
          onChange={(event) => setContactPerson(event.target.value)}
        />
        <TextField
          label="Telepon"
          type="tel"
          inputMode="tel"
          value={phone}
          onChange={(event) => setPhone(event.target.value)}
        />
        <TextField
          label="Alamat"
          value={address}
          onChange={(event) => setAddress(event.target.value)}
        />
        <TextareaField
          label="Catatan"
          value={notes}
          rows={2}
          onChange={(event) => setNotes(event.target.value)}
        />
        {supplier ? (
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
            {saving ? "Menyimpan..." : "Simpan Supplier"}
          </Button>
        </div>
      </form>
      )}
    </Modal>
  );
}

function SupplierStatusDialog({
  supplier,
  onClose,
  onConfirm,
}: {
  supplier: Supplier | null;
  onClose: () => void;
  onConfirm: () => Promise<void>;
}) {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    setBusy(false);
    setError(null);
  }, [supplier]);

  const confirm = async () => {
    setBusy(true);
    setError(null);
    try {
      await onConfirm();
    } catch (saveError) {
      setError(errorMessage(saveError, "Gagal mengubah status supplier."));
    } finally {
      setBusy(false);
    }
  };

  const activate = supplier ? !supplier.is_active : false;
  return (
    <Modal
      open={supplier !== null}
      onClose={() => {
        if (!busy) onClose();
      }}
      title={`${activate ? "Aktifkan" : "Nonaktifkan"} supplier?`}
      description="Konfirmasi perubahan status supplier."
      variant="warning"
    >
      <div className="space-y-4">
        <p className="text-sm text-on-surface-variant">{supplier?.name}</p>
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

function SupplierActions({
  supplier,
  canWrite,
  onEdit,
  onStatus,
}: {
  supplier: Supplier;
  canWrite: boolean;
  onEdit: () => void;
  onStatus: () => void;
}) {
  return (
    <div className="flex flex-wrap gap-2">
      <Link
        to={`/supplier/${supplier.id}`}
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
            variant={supplier.is_active ? "danger" : "outlined"}
            onClick={onStatus}
          >
            {supplier.is_active ? "Nonaktifkan" : "Aktifkan"}
          </Button>
        </>
      ) : null}
    </div>
  );
}

export function SuppliersPage() {
  const { user } = useAuth();
  const canRead = user?.role === "OWNER" || user?.role === "ADMIN";
  const canWrite = user?.role === "ADMIN";
  const [items, setItems] = useState<Supplier[]>([]);
  const [total, setTotal] = useState(0);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [search, setSearch] = useState("");
  const [debouncedSearch, setDebouncedSearch] = useState("");
  const [status, setStatus] = useState<SupplierStatus>("ACTIVE");
  const [offset, setOffset] = useState(0);
  const [reload, setReload] = useState(0);
  const [editorOpen, setEditorOpen] = useState(false);
  const [editing, setEditing] = useState<Supplier | null>(null);
  const [statusTarget, setStatusTarget] = useState<Supplier | null>(null);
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
    if (!canRead) {
      setLoading(false);
      return;
    }
    let active = true;
    setLoading(true);
    setError(null);
    void listSuppliers({
      search: debouncedSearch,
      status,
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
          setError(errorMessage(loadError, "Gagal memuat daftar supplier."));
        }
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [canRead, debouncedSearch, offset, reload, status]);

  const openNew = () => {
    setEditing(null);
    setActionError(null);
    setEditorOpen(true);
  };

  const openEdit = async (supplierId: string) => {
    setActionError(null);
    try {
      setEditing(await getSupplier(supplierId));
      setEditorOpen(true);
    } catch (loadError) {
      setActionError(errorMessage(loadError, "Gagal memuat supplier."));
    }
  };

  const saveStatus = async () => {
    if (!statusTarget) return;
    const current = await getSupplier(statusTarget.id);
    await upsertSupplier({
      id: current.id,
      name: current.name,
      contactPerson: current.contact_person ?? "",
      phone: current.phone ?? "",
      address: current.address ?? "",
      notes: current.notes ?? "",
      isActive: !statusTarget.is_active,
    });
    setStatusTarget(null);
    setOffset(0);
    setNotice(
      `${current.name} ${statusTarget.is_active ? "dinonaktifkan" : "diaktifkan"}.`,
    );
    setReload((value) => value + 1);
  };

  if (!canRead) {
    return (
      <Card className="p-5">
        <StatusBadge kind="error">Tidak memiliki akses</StatusBadge>
        <p className="mt-3 text-sm text-on-surface-variant">
          Halaman supplier hanya tersedia untuk OWNER dan ADMIN.
        </p>
      </Card>
    );
  }

  return (
    <section className="space-y-5" aria-labelledby="suppliers-title">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div className="flex items-center gap-3">
          <h1 id="suppliers-title" className="text-xl font-semibold text-on-surface">
            Daftar Supplier
          </h1>
          {user?.role === "OWNER" ? (
            <StatusBadge kind="neutral">Hanya baca</StatusBadge>
          ) : null}
        </div>
        {canWrite ? (
          <Button icon={<Plus aria-hidden="true" size={18} />} onClick={openNew}>
            Tambah Supplier
          </Button>
        ) : null}
      </div>

      <div className="flex flex-col gap-3 sm:flex-row sm:items-end">
        <TextField
          label="Cari supplier"
          type="search"
          value={search}
          placeholder="Cari nama, kontak, atau telepon"
          onChange={(event) => {
            setSearch(event.target.value);
            setOffset(0);
          }}
        />
        <SelectField
          label="Status"
          value={status}
          className="sm:max-w-52"
          onChange={(event) => {
            setStatus(event.target.value as SupplierStatus);
            setOffset(0);
          }}
        >
          <option value="ACTIVE">Aktif</option>
          <option value="INACTIVE">Nonaktif</option>
          <option value="ALL">Semua status</option>
        </SelectField>
      </div>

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
        <div role="status" aria-label="Memuat supplier" className="space-y-3">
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
            title="Supplier tidak ditemukan"
            description={
              debouncedSearch
                ? "Coba kata pencarian lain."
                : "Belum ada supplier untuk status yang dipilih."
            }
            action={canWrite ? <Button onClick={openNew}>Tambah Supplier</Button> : null}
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
                  <th scope="col" className="px-4 py-3 font-medium">Status</th>
                  <th scope="col" className="px-4 py-3 text-right font-medium">Aksi</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-outline-variant">
                {items.map((supplier) => (
                  <tr key={supplier.id}>
                    <td className="px-4 py-3 font-medium">{supplier.name}</td>
                    <td className="px-4 py-3 tabular-nums">{supplier.phone || "—"}</td>
                    <td className="px-4 py-3">
                      <StatusBadge kind={supplier.is_active ? "success" : "neutral"}>
                        {supplier.is_active ? "Aktif" : "Nonaktif"}
                      </StatusBadge>
                    </td>
                    <td className="px-4 py-2">
                      <div className="flex justify-end">
                        <SupplierActions
                          supplier={supplier}
                          canWrite={canWrite}
                          onEdit={() => void openEdit(supplier.id)}
                          onStatus={() => setStatusTarget(supplier)}
                        />
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <div className="space-y-3 lg:hidden">
            {items.map((supplier) => (
              <Card key={supplier.id} className="space-y-3 p-4">
                <div className="flex items-start justify-between gap-3">
                  <h2 className="font-semibold text-on-surface">{supplier.name}</h2>
                  <StatusBadge kind={supplier.is_active ? "success" : "neutral"}>
                    {supplier.is_active ? "Aktif" : "Nonaktif"}
                  </StatusBadge>
                </div>
                <p className="text-sm text-on-surface-variant">
                  {supplier.phone || "Telepon belum diisi"}
                </p>
                <SupplierActions
                  supplier={supplier}
                  canWrite={canWrite}
                  onEdit={() => void openEdit(supplier.id)}
                  onStatus={() => setStatusTarget(supplier)}
                />
              </Card>
            ))}
          </div>
          <div className="flex flex-wrap items-center justify-between gap-3">
            <p className="text-sm text-on-surface-variant">
              Menampilkan {offset + 1}–{offset + items.length} dari {total} supplier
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

      <SupplierEditor
        open={editorOpen}
        supplier={editing}
        onClose={() => setEditorOpen(false)}
        onSaved={() => {
          setEditorOpen(false);
          setOffset(0);
          setNotice(editing ? "Supplier berhasil diperbarui." : "Supplier berhasil ditambahkan.");
          setReload((value) => value + 1);
        }}
      />
      <SupplierStatusDialog
        supplier={statusTarget}
        onClose={() => setStatusTarget(null)}
        onConfirm={saveStatus}
      />
    </section>
  );
}

export function SupplierDetailPage() {
  const { supplierId = "" } = useParams();
  const navigate = useNavigate();
  const { user } = useAuth();
  const canWrite = user?.role === "ADMIN";
  const canRead = user?.role === "OWNER" || canWrite;
  const [supplier, setSupplier] = useState<Supplier | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [reload, setReload] = useState(0);
  const [editorOpen, setEditorOpen] = useState(false);

  useEffect(() => {
    if (!canRead) {
      setLoading(false);
      return;
    }
    let active = true;
    setLoading(true);
    setError(null);
    void getSupplier(supplierId)
      .then((result) => {
        if (active) setSupplier(result);
      })
      .catch((loadError: unknown) => {
        if (active) setError(errorMessage(loadError, "Gagal memuat supplier."));
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [canRead, reload, supplierId]);

  if (!canRead) {
    return (
      <Card className="p-5">
        <StatusBadge kind="error">Tidak memiliki akses</StatusBadge>
      </Card>
    );
  }

  if (loading) {
    return (
      <div role="status" aria-label="Memuat detail supplier" className="space-y-3">
        <Skeleton className="h-14 w-full" />
        <Skeleton className="h-48 w-full" />
      </div>
    );
  }

  if (error || !supplier) {
    return (
      <ErrorState
        description={error ?? "Supplier tidak ditemukan."}
        onRetry={() => setReload((value) => value + 1)}
      />
    );
  }

  return (
    <section className="space-y-5" aria-labelledby="supplier-detail-title">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div className="flex items-center gap-3">
          <Button
            variant="outlined"
            icon={<ArrowLeft aria-hidden="true" size={17} />}
            onClick={() => navigate("/supplier")}
          >
            Kembali
          </Button>
          <div>
            <h1 id="supplier-detail-title" className="text-xl font-semibold text-on-surface">
              {supplier.name}
            </h1>
            <StatusBadge kind={supplier.is_active ? "success" : "neutral"}>
              {supplier.is_active ? "Aktif" : "Nonaktif"}
            </StatusBadge>
          </div>
        </div>
        {canWrite ? (
          <Button variant="tonal" icon={<Pencil aria-hidden="true" size={17} />} onClick={() => setEditorOpen(true)}>
            Ubah Supplier
          </Button>
        ) : <StatusBadge kind="neutral">Hanya baca</StatusBadge>}
      </div>
      <Card className="p-5">
        <h2 className="text-lg font-semibold text-on-surface">Informasi Supplier</h2>
        <dl className="mt-4 grid gap-4 sm:grid-cols-2">
          <div>
            <dt className="text-sm text-on-surface-variant">Nama Kontak</dt>
            <dd className="mt-1 font-medium">{supplier.contact_person || "—"}</dd>
          </div>
          <div>
            <dt className="text-sm text-on-surface-variant">Telepon</dt>
            <dd className="mt-1 font-medium tabular-nums">{supplier.phone || "—"}</dd>
          </div>
          <div>
            <dt className="text-sm text-on-surface-variant">Alamat</dt>
            <dd className="mt-1 font-medium">{supplier.address || "—"}</dd>
          </div>
          <div>
            <dt className="text-sm text-on-surface-variant">Catatan</dt>
            <dd className="mt-1 font-medium">{supplier.notes || "—"}</dd>
          </div>
        </dl>
      </Card>
      <SupplierEditor
        open={editorOpen}
        supplier={supplier}
        onClose={() => setEditorOpen(false)}
        onSaved={() => {
          setEditorOpen(false);
          setReload((value) => value + 1);
        }}
      />
    </section>
  );
}
