import { fireEvent, render, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { ConnectionGuard } from "./ConnectionGuard";
import type { ConnectionStatus } from "../services/statusService";

let connectionStatus: ConnectionStatus = "online";
const checkConnection = vi.fn();

vi.mock("../services/statusService", () => ({
  useConnectionStatus: () => ({
    status: connectionStatus,
    checkConnection,
  }),
}));

beforeEach(() => {
  connectionStatus = "online";
  checkConnection.mockReset();
});

describe("ConnectionGuard", () => {
  it("merender konten normal saat online", () => {
    render(
      <ConnectionGuard>
        <button>Klik Konten</button>
      </ConnectionGuard>,
    );

    expect(screen.getByRole("button", { name: "Klik Konten" })).toBeEnabled();
  });

  it("menampilkan overlay dan meniadakan konten saat offline", () => {
    connectionStatus = "offline";
    render(
      <ConnectionGuard>
        <button>Klik Konten</button>
      </ConnectionGuard>,
    );

    expect(screen.getByText("Koneksi Terputus")).toBeInTheDocument();
    expect(
      screen.getByRole("button", { name: "Coba Hubungkan Kembali" }),
    ).toBeInTheDocument();

    const content = screen.getByRole("button", { name: "Klik Konten" });
    expect(content.parentElement).toHaveClass("pointer-events-none");

    fireEvent.click(
      screen.getByRole("button", { name: "Coba Hubungkan Kembali" }),
    );
    expect(checkConnection).toHaveBeenCalledTimes(1);
  });
});
