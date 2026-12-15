import { fireEvent, render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, it, vi } from "vitest";
import { DateField } from "./DateField";

describe("DateField", () => {
  it("menampilkan nilai ISO awal sebagai DD-MM-YYYY", () => {
    render(<DateField label="Tanggal" value="2026-12-15" onChange={vi.fn()} />);
    expect(screen.getByLabelText("Tanggal")).toHaveValue("15-12-2026");
    expect(screen.getByPlaceholderText("DD-MM-YYYY")).toBeInTheDocument();
  });

  it("mengetik 15122026 menghasilkan tampilan 15-12-2026 dan ISO 2026-12-15", async () => {
    const user = userEvent.setup();
    const onChange = vi.fn();
    render(<DateField label="Tanggal" value="" onChange={onChange} />);

    await user.type(screen.getByLabelText("Tanggal"), "15122026");

    expect(screen.getByLabelText("Tanggal")).toHaveValue("15-12-2026");
    expect(onChange).toHaveBeenLastCalledWith("2026-12-15");
  });

  it("tanggal tidak valid memberi galat inline dan nilai kosong", async () => {
    const user = userEvent.setup();
    const onChange = vi.fn();
    render(<DateField label="Tanggal" value="" onChange={onChange} />);

    await user.type(screen.getByLabelText("Tanggal"), "31022026");
    await user.tab();

    expect(
      await screen.findByText(/Tanggal tidak valid\. Gunakan format DD-MM-YYYY\./i),
    ).toBeInTheDocument();
    expect(onChange).toHaveBeenLastCalledWith("");
    expect(screen.getByLabelText("Tanggal")).toHaveAttribute("aria-invalid", "true");
  });

  it("melanggar max memberi pesan tidak boleh di masa depan", async () => {
    const user = userEvent.setup();
    render(<DateField label="Tanggal" value="" max="2026-12-15" onChange={vi.fn()} />);

    await user.type(screen.getByLabelText("Tanggal"), "16122026");
    await user.tab();

    expect(
      await screen.findByText("Tanggal tidak boleh di masa depan."),
    ).toBeInTheDocument();
  });

  it("melanggar min memberi pesan tidak boleh sudah lewat", async () => {
    const user = userEvent.setup();
    render(<DateField label="Tanggal" value="" min="2026-12-15" onChange={vi.fn()} />);

    await user.type(screen.getByLabelText("Tanggal"), "14122026");
    await user.tab();

    expect(
      await screen.findByText("Tanggal tidak boleh sudah lewat."),
    ).toBeInTheDocument();
  });

  it("paste format ISO dan slash dinormalkan ke mask DD-MM-YYYY", () => {
    const onChange = vi.fn();
    render(<DateField label="Tanggal" value="" onChange={onChange} />);
    const input = screen.getByLabelText("Tanggal");

    fireEvent.change(input, { target: { value: "2026-12-15" } });
    expect(input).toHaveValue("15-12-2026");
    expect(onChange).toHaveBeenLastCalledWith("2026-12-15");

    fireEvent.change(input, { target: { value: "05/01/2027" } });
    expect(input).toHaveValue("05-01-2027");
    expect(onChange).toHaveBeenLastCalledWith("2027-01-05");
  });

  it("required kosong saat blur memberi pesan wajib diisi", async () => {
    const user = userEvent.setup();
    render(<DateField label="Tanggal" value="" required onChange={vi.fn()} />);

    await user.click(screen.getByLabelText("Tanggal"));
    await user.tab();

    expect(await screen.findByText("Tanggal wajib diisi.")).toBeInTheDocument();
  });

  it("tombol kalender ≥44px tersedia", () => {
    render(<DateField label="Tanggal" value="" onChange={vi.fn()} />);
    const button = screen.getByRole("button", { name: "Pilih tanggal" });
    expect(button).toBeInTheDocument();
    expect(button.className).toMatch(/size-11/);
  });
});
