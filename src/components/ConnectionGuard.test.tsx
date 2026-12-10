import { fireEvent, render, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  ConnectionGuard
} from "./ConnectionGuard";
import { useConnectionIndicator } from "./connectionContext";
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

function ConnectionState() {
  const { browserOnline, status } = useConnectionIndicator();
  return <output>{`${browserOnline}:${status}`}</output>;
}

describe("ConnectionGuard", () => {
  it("merender konten normal saat backend terkonfirmasi", () => {
    render(
      <ConnectionGuard>
        <button>Klik Konten</button>
      </ConnectionGuard>,
    );

    expect(screen.getByRole("button", { name: "Klik Konten" })).toBeEnabled();
  });

  it("memblokir tindakan saat backend tidak terjangkau", () => {
    connectionStatus = "offline";
    render(
      <ConnectionGuard>
        <button>Klik Konten</button>
      </ConnectionGuard>,
    );

    expect(
      screen.getByRole("heading", {
        name: "Sistem sedang tidak dapat digunakan.",
      }),
    ).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Coba Lagi" })).toBeInTheDocument();

    const content = screen.getByText("Klik Konten");
    expect(content.parentElement).toHaveAttribute("inert");

    fireEvent.click(screen.getByRole("button", { name: "Coba Lagi" }));
    expect(checkConnection).toHaveBeenCalledTimes(1);
  });

  it("memperbarui petunjuk browser tanpa memblokir sebelum backend gagal", () => {
    const originalOnline = navigator.onLine;
    render(
      <ConnectionGuard>
        <ConnectionState />
      </ConnectionGuard>,
    );
    expect(screen.getByText("true:online")).toBeInTheDocument();

    Object.defineProperty(navigator, "onLine", {
      configurable: true,
      value: false,
    });
    fireEvent(window, new Event("offline"));

    expect(screen.getByText("false:online")).toBeInTheDocument();
    expect(
      screen.queryByRole("alertdialog", {
        name: "Sistem sedang tidak dapat digunakan.",
      }),
    ).not.toBeInTheDocument();
    Object.defineProperty(navigator, "onLine", {
      configurable: true,
      value: originalOnline,
    });
  });
});
