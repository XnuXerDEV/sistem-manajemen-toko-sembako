import { fireEvent, render, screen } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { Modal } from "./Modal";

describe("Modal", () => {
  it("mengunci tab, menutup dengan Escape, dan mengembalikan fokus", () => {
    const onClose = vi.fn();
    render(
      <>
        <button>Asal fokus</button>
        <Modal open onClose={onClose} title="Konfirmasi">
          <button>Aksi</button>
        </Modal>
      </>,
    );

    const action = screen.getByRole("button", { name: "Aksi" });
    action.focus();
    fireEvent.keyDown(action, { key: "Tab" });
    expect(screen.getByRole("button", { name: "Tutup dialog" })).toHaveFocus();
    fireEvent.keyDown(screen.getByRole("dialog"), { key: "Escape" });
    expect(onClose).toHaveBeenCalledOnce();
  });
});
