/**
 * MD5 untuk kebutuhan subjek persetujuan (`CASH_EXPENSE.note_hash`).
 * Server menghitung `md5(v_note)` di PostgreSQL; WebCrypto tidak
 * menyediakan MD5 sehingga implementasi murni ini dipakai di browser.
 * Bukan untuk keamanan/kata sandi — hanya menyamakan nilai hash subjek.
 */

const SHIFTS = [
  7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
  5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
  4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
  6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
];

const TABLE = Array.from({ length: 64 }, (_, index) =>
  Math.floor(Math.abs(Math.sin(index + 1)) * 0x100000000) >>> 0,
);

function rotateLeft(value: number, shift: number): number {
  return ((value << shift) | (value >>> (32 - shift))) >>> 0;
}

function wordToHex(word: number): string {
  let output = "";
  for (let i = 0; i < 4; i += 1) {
    output += ((word >>> (i * 8)) & 0xff).toString(16).padStart(2, "0");
  }
  return output;
}

export function md5(input: string): string {
  const bytes = new TextEncoder().encode(input);
  const totalLength = Math.ceil((bytes.length + 9) / 64) * 64;
  const buffer = new Uint8Array(totalLength);
  buffer.set(bytes);
  buffer[bytes.length] = 0x80;

  const view = new DataView(buffer.buffer);
  const bitLength = bytes.length * 8;
  view.setUint32(totalLength - 8, bitLength >>> 0, true);
  view.setUint32(totalLength - 4, Math.floor(bitLength / 0x100000000), true);

  let a0 = 0x67452301;
  let b0 = 0xefcdab89;
  let c0 = 0x98badcfe;
  let d0 = 0x10325476;

  const words = new Uint32Array(16);
  for (let offset = 0; offset < totalLength; offset += 64) {
    for (let i = 0; i < 16; i += 1) {
      words[i] = view.getUint32(offset + i * 4, true);
    }

    let a = a0;
    let b = b0;
    let c = c0;
    let d = d0;

    for (let i = 0; i < 64; i += 1) {
      let f: number;
      let g: number;
      if (i < 16) {
        f = (b & c) | (~b & d);
        g = i;
      } else if (i < 32) {
        f = (d & b) | (~d & c);
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        f = b ^ c ^ d;
        g = (3 * i + 5) % 16;
      } else {
        f = c ^ (b | ~d);
        g = (7 * i) % 16;
      }

      const sum = (a + (f >>> 0) + TABLE[i] + words[g]) % 0x100000000;
      const rotated = rotateLeft(sum >>> 0, SHIFTS[i]);

      a = d;
      d = c;
      c = b;
      b = (b + rotated) % 0x100000000;
    }

    a0 = (a0 + a) % 0x100000000;
    b0 = (b0 + b) % 0x100000000;
    c0 = (c0 + c) % 0x100000000;
    d0 = (d0 + d) % 0x100000000;
  }

  return (
    wordToHex(a0) + wordToHex(b0) + wordToHex(c0) + wordToHex(d0)
  ).toLowerCase();
}
