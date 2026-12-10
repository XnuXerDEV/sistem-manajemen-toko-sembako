import { useEffect, useState, type FormEvent } from "react";
import { Button } from "../components/ui/Button";
import { Modal } from "../components/ui/Modal";
import { SelectField, TextField } from "../components/ui/FormFields";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  ProductServiceError,
  upsertCategory,
  upsertUnit,
  type Category,
  type Unit,
} from "../services/productService";

interface ManagerDialogProps {
  open: boolean;
  categories: Category[];
  units: Unit[];
  canWrite: boolean;
  onClose: () => void;
  onSaved: () => Promise<void>;
}

function showError(error: unknown, fallback: string): string {
  return error instanceof ProductServiceError ? error.message : fallback;
}

export function CategoryManagerDialog({
  open,
  categories,
  units: _units,
  canWrite,
  onClose,
  onSaved,
}: ManagerDialogProps) {
  const [editing, setEditing] = useState<Category | null>(null);
  const [name, setName] = useState("");
  const [parentId, setParentId] = useState("");
  const [isActive, setIsActive] = useState(true);
  const [confirmDeactivation, setConfirmDeactivation] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    if (!open) return;
    setEditing(null);
    setName("");
    setParentId("");
    setIsActive(true);
    setConfirmDeactivation(false);
    setError(null);
  }, [open]);

  const edit = (category: Category) => {
    setEditing(category);
    setName(category.name);
    setParentId(category.parent_id ?? "");
    setIsActive(category.is_active);
    setConfirmDeactivation(false);
    setError(null);
  };

  const reset = () => {
    setEditing(null);
    setName("");
    setParentId("");
    setIsActive(true);
    setConfirmDeactivation(false);
    setError(null);
  };

  const save = async () => {
    if (!canWrite || !name.trim()) {
      setError("Nama kategori wajib diisi.");
      return;
    }
    setSaving(true);
    setError(null);
    try {
      await upsertCategory({
        id: editing?.id,
        name,
        parentId: parentId || null,
        isActive,
      });
      await onSaved();
      reset();
    } catch (saveError) {
      setError(showError(saveError, "Gagal menyimpan kategori."));
    } finally {
      setSaving(false);
    }
  };

  const submit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (!canWrite || !name.trim()) {
      setError("Nama kategori wajib diisi.");
      return;
    }
    if (editing?.is_active && !isActive) {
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
      title={confirmDeactivation ? "Nonaktifkan kategori?" : "Kelola Kategori"}
      description={
        confirmDeactivation
          ? "Kategori ini tidak lagi tersedia saat memilih produk."
          : "Atur kategori utama dan subkategori produk."
      }
      variant={confirmDeactivation ? "warning" : "standard"}
    >
      {!canWrite ? (
        <StatusBadge kind="neutral" className="mb-4">
          Hanya baca
        </StatusBadge>
      ) : null}
      {confirmDeactivation ? (
        <div className="space-y-5">
          <p className="text-sm leading-6 text-on-surface-variant">
            {editing?.name}
          </p>
          {error ? (
            <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
              {error}
            </p>
          ) : null}
          <div className="flex justify-end gap-3">
            <Button
              variant="outlined"
              disabled={saving}
              onClick={() => setConfirmDeactivation(false)}
            >
              Kembali
            </Button>
            <Button
              variant="danger"
              disabled={saving}
              onClick={() => void save()}
            >
              {saving ? "Menyimpan..." : "Ya, nonaktifkan"}
            </Button>
          </div>
        </div>
      ) : (
        <div className="max-h-[calc(100dvh-14rem)] space-y-5 overflow-y-auto pr-1">
        <ul className="divide-y divide-outline-variant rounded-sm border border-outline-variant">
          {categories.length ? (
            categories.map((category) => (
              <li
                key={category.id}
                className="flex min-h-14 items-center justify-between gap-3 px-3 py-2"
              >
                <div className="min-w-0">
                  <p className="truncate text-sm font-medium text-on-surface">
                    {category.parent_id ? "— " : ""}
                    {category.name}
                  </p>
                  <p className="text-xs text-on-surface-variant">
                    {category.is_active ? "Aktif" : "Nonaktif"}
                  </p>
                </div>
                {canWrite ? (
                  <Button
                    variant="outlined"
                    onClick={() => edit(category)}
                  >
                    Ubah
                  </Button>
                ) : null}
              </li>
            ))
          ) : (
            <li className="p-4 text-sm text-on-surface-variant">
              Belum ada kategori.
            </li>
          )}
        </ul>

        {canWrite ? (
          <form onSubmit={submit} className="space-y-4 rounded-md bg-surface-container-low p-4">
            <h3 className="font-semibold text-on-surface">
              {editing ? "Ubah kategori" : "Tambah kategori"}
            </h3>
            {error ? (
              <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
                {error}
              </p>
            ) : null}
            <TextField
              label="Nama kategori"
              value={name}
              required
              onChange={(event) => setName(event.target.value)}
            />
            <SelectField
              label="Kategori induk (opsional)"
              value={parentId}
              onChange={(event) => setParentId(event.target.value)}
            >
              <option value="">Tanpa induk</option>
              {categories
                .filter(
                  (category) =>
                    category.parent_id === null && category.id !== editing?.id,
                )
                .map((category) => (
                  <option key={category.id} value={category.id}>
                    {category.name}
                  </option>
                ))}
            </SelectField>
            <label className="flex min-h-11 items-center gap-3 text-sm font-medium text-on-surface">
              <input
                type="checkbox"
                checked={isActive}
                onChange={(event) => setIsActive(event.target.checked)}
                className="size-5 accent-primary"
              />
              Kategori aktif
            </label>
            <div className="flex flex-wrap justify-end gap-3">
              {editing ? (
                <Button
                  variant="outlined"
                  disabled={saving}
                  onClick={reset}
                >
                  Batal ubah
                </Button>
              ) : null}
              <Button type="submit" disabled={saving}>
                {saving ? "Menyimpan..." : "Simpan kategori"}
              </Button>
            </div>
          </form>
        ) : null}
        </div>
      )}
    </Modal>
  );
}

export function UnitManagerDialog({
  open,
  categories: _categories,
  units,
  canWrite,
  onClose,
  onSaved,
}: ManagerDialogProps) {
  const [editing, setEditing] = useState<Unit | null>(null);
  const [code, setCode] = useState("");
  const [name, setName] = useState("");
  const [allowFraction, setAllowFraction] = useState(false);
  const [isActive, setIsActive] = useState(true);
  const [confirmDeactivation, setConfirmDeactivation] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    if (!open) return;
    setEditing(null);
    setCode("");
    setName("");
    setAllowFraction(false);
    setIsActive(true);
    setConfirmDeactivation(false);
    setError(null);
  }, [open]);

  const edit = (unit: Unit) => {
    setEditing(unit);
    setCode(unit.code);
    setName(unit.name);
    setAllowFraction(unit.allow_fraction);
    setIsActive(unit.is_active);
    setConfirmDeactivation(false);
    setError(null);
  };

  const reset = () => {
    setEditing(null);
    setCode("");
    setName("");
    setAllowFraction(false);
    setIsActive(true);
    setConfirmDeactivation(false);
    setError(null);
  };

  const save = async () => {
    if (!canWrite || !code.trim() || !name.trim()) {
      setError("Kode dan nama satuan wajib diisi.");
      return;
    }
    setSaving(true);
    setError(null);
    try {
      await upsertUnit({
        id: editing?.id,
        code,
        name,
        allowFraction,
        isActive,
      });
      await onSaved();
      reset();
    } catch (saveError) {
      setError(showError(saveError, "Gagal menyimpan satuan."));
    } finally {
      setSaving(false);
    }
  };

  const submit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (!canWrite || !code.trim() || !name.trim()) {
      setError("Kode dan nama satuan wajib diisi.");
      return;
    }
    if (editing?.is_active && !isActive) {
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
      title={confirmDeactivation ? "Nonaktifkan satuan?" : "Kelola Satuan"}
      description={
        confirmDeactivation
          ? "Satuan ini tidak lagi tersedia untuk produk baru."
          : "Kode satuan harus unik. Produk aktif tidak dapat memakai satuan nonaktif."
      }
      variant={confirmDeactivation ? "warning" : "standard"}
    >
      {!canWrite ? (
        <StatusBadge kind="neutral" className="mb-4">
          Hanya baca
        </StatusBadge>
      ) : null}
      {confirmDeactivation ? (
        <div className="space-y-5">
          <p className="text-sm leading-6 text-on-surface-variant">
            {name} ({code})
          </p>
          {error ? (
            <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
              {error}
            </p>
          ) : null}
          <div className="flex justify-end gap-3">
            <Button
              variant="outlined"
              disabled={saving}
              onClick={() => setConfirmDeactivation(false)}
            >
              Kembali
            </Button>
            <Button
              variant="danger"
              disabled={saving}
              onClick={() => void save()}
            >
              {saving ? "Menyimpan..." : "Ya, nonaktifkan"}
            </Button>
          </div>
        </div>
      ) : (
        <div className="max-h-[calc(100dvh-14rem)] space-y-5 overflow-y-auto pr-1">
        <ul className="divide-y divide-outline-variant rounded-sm border border-outline-variant">
          {units.length ? (
            units.map((unit) => (
              <li
                key={unit.id}
                className="flex min-h-14 items-center justify-between gap-3 px-3 py-2"
              >
                <div className="min-w-0">
                  <p className="truncate text-sm font-medium text-on-surface">
                    {unit.name} <span className="font-mono text-xs">({unit.code})</span>
                  </p>
                  <p className="text-xs text-on-surface-variant">
                    {unit.allow_fraction ? "Boleh pecahan" : "Bilangan bulat"}
                    {" · "}
                    {unit.is_active ? "Aktif" : "Nonaktif"}
                  </p>
                </div>
                {canWrite ? (
                  <Button variant="outlined" onClick={() => edit(unit)}>
                    Ubah
                  </Button>
                ) : null}
              </li>
            ))
          ) : (
            <li className="p-4 text-sm text-on-surface-variant">
              Belum ada satuan.
            </li>
          )}
        </ul>

        {canWrite ? (
          <form onSubmit={submit} className="space-y-4 rounded-md bg-surface-container-low p-4">
            <h3 className="font-semibold text-on-surface">
              {editing ? "Ubah satuan" : "Tambah satuan"}
            </h3>
            {error ? (
              <p role="alert" className="rounded-sm bg-error-container p-3 text-sm text-on-error-container">
                {error}
              </p>
            ) : null}
            <TextField
              label="Kode satuan"
              value={code}
              required
              onChange={(event) => setCode(event.target.value)}
              className="font-mono"
            />
            <TextField
              label="Nama satuan"
              value={name}
              required
              onChange={(event) => setName(event.target.value)}
            />
            <label className="flex min-h-11 items-center gap-3 text-sm font-medium text-on-surface">
              <input
                type="checkbox"
                checked={allowFraction}
                onChange={(event) => setAllowFraction(event.target.checked)}
                className="size-5 accent-primary"
              />
              Boleh menggunakan pecahan
            </label>
            <label className="flex min-h-11 items-center gap-3 text-sm font-medium text-on-surface">
              <input
                type="checkbox"
                checked={isActive}
                onChange={(event) => setIsActive(event.target.checked)}
                className="size-5 accent-primary"
              />
              Satuan aktif
            </label>
            <div className="flex flex-wrap justify-end gap-3">
              {editing ? (
                <Button
                  variant="outlined"
                  disabled={saving}
                  onClick={reset}
                >
                  Batal ubah
                </Button>
              ) : null}
              <Button type="submit" disabled={saving}>
                {saving ? "Menyimpan..." : "Simpan satuan"}
              </Button>
            </div>
          </form>
        ) : null}
        </div>
      )}
    </Modal>
  );
}
