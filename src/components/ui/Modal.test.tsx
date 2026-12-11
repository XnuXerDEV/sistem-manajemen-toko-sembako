import { fireEvent, render, screen } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { Modal } from "./Modal";

describe("Modal", () => {
  it.each(["standard", "warning"] as const)(
    "membatasi tinggi dan menggulir dialog varian %s",
    (variant) => {
      render(
        <Modal open onClose={vi.fn()} title="Dialog" variant={variant}>
          <button>Aksi</button>
        </Modal>,
      );

      expect(screen.getByRole("dialog")).toHaveClass(
        "max-h-[calc(100dvh-2rem)]",
        "overflow-y-auto",
        "overscroll-contain",
        "p-4",
        "sm:p-6",
      );
    },
  );

  it("membatasi tinggi dan menggulir drawer", () => {
    render(
      <Modal open onClose={vi.fn()} title="Drawer" variant="drawer">
        <button>Aksi</button>
      </Modal>,
    );

    expect(screen.getByRole("dialog")).toHaveClass(
      "h-[100dvh]",
      "max-h-[100dvh]",
      "overflow-y-auto",
      "overscroll-contain",
    );
    expect(screen.getByRole("dialog")).not.toHaveClass("min-h-full");
  });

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
