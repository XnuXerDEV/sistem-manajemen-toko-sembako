import "@testing-library/jest-dom/vitest";
import { cleanup } from "@testing-library/react";
import { afterEach } from "vitest";

// Vitest dijalankan tanpa `globals`, sehingga pembersihan otomatis
// Testing Library (yang mendaftar lewat afterEach global) tidak terpasang.
afterEach(() => {
  cleanup();
});
