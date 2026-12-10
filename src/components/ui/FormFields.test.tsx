import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import { SelectField, TextareaField, TextField } from "./FormFields";

describe("FormFields", () => {
  it("menghubungkan label, bantuan, dan galat pada kontrol", () => {
    render(
      <>
        <TextField label="Nama" error="Nama wajib diisi" />
        <SelectField label="Kategori" helperText="Pilih kategori" />
        <TextareaField label="Catatan" helperText="Maksimal 500 karakter" />
      </>,
    );

    expect(screen.getByLabelText("Nama")).toHaveAttribute("aria-invalid", "true");
    expect(screen.getByText("Nama wajib diisi")).toBeInTheDocument();
    expect(screen.getByLabelText("Kategori")).toHaveAttribute(
      "aria-describedby",
    );
    expect(screen.getByLabelText("Catatan")).toHaveAttribute(
      "aria-describedby",
    );
  });
});
