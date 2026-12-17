/**
 * Validasi klien PIN 6 digit; aturan trivial mengikuti fn_pin_is_trivial
 * di migration 20261219100000_pin_approvals.sql agar pesan cepat sama
 * dengan pesan server.
 */

const STATIC_TRIVIAL = new Set([
  "123123",
  "112233",
  "121212",
  "123321",
  "100100",
  "222333",
]);

export function isTrivialPin(pin: string): boolean {
  if (!/^\d{6}$/.test(pin)) return true;
  if (/^(.)\1{5}$/.test(pin)) return true;
  if (STATIC_TRIVIAL.has(pin)) return true;
  const digits = Array.from(pin, (char) => Number(char));
  const ascending = digits
    .slice(1)
    .every((digit, index) => (digit - digits[index] + 10) % 10 === 1);
  const descending = digits
    .slice(1)
    .every((digit, index) => (digit - digits[index] + 10) % 10 === 9);
  return ascending || descending;
}

export function validatePinFormat(pin: string): string | null {
  if (!/^\d{6}$/.test(pin)) return "PIN harus tepat 6 digit angka.";
  if (isTrivialPin(pin)) return "PIN terlalu mudah ditebak.";
  return null;
}
