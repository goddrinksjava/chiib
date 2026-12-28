// Minimal ISO/IEC 18004 QR Code Version 3-L (29x29, Byte mode, up to 53 ASCII bytes)
// encoder for rendering ADB Wi-Fi pairing QR codes as inline SVG with zero dependencies.

const SIZE = 29;
const DATA_CODEWORDS = 55;
const EC_CODEWORDS = 15;

function gfMul(a: number, b: number): number {
  let r = 0;
  let x = a;
  let y = b;
  while (y > 0) {
    if (y & 1) r ^= x;
    x <<= 1;
    if (x & 0x100) x ^= 0x11d;
    y >>= 1;
  }
  return r;
}

function rsGeneratorPoly(degree: number): number[] {
  let poly = [1];
  let root = 1;
  for (let i = 0; i < degree; i++) {
    const next = new Array<number>(poly.length + 1).fill(0);
    for (let j = 0; j < poly.length; j++) {
      next[j] ^= poly[j];
      next[j + 1] ^= gfMul(poly[j], root);
    }
    poly = next;
    root = gfMul(root, 2);
  }
  return poly;
}

function rsRemainder(data: number[], ecLen: number): number[] {
  const gen = rsGeneratorPoly(ecLen);
  const rem = new Array<number>(ecLen).fill(0);
  for (const b of data) {
    const factor = b ^ rem[0];
    rem.shift();
    rem.push(0);
    if (factor !== 0) {
      for (let i = 0; i < ecLen; i++) {
        rem[i] ^= gfMul(gen[i + 1], factor);
      }
    }
  }
  return rem;
}

function encodeDataCodewords(text: string): number[] {
  const bytes = Array.from(Buffer.from(text, 'utf8'));
  if (bytes.length > 53) {
    throw new Error(`QR payload too long for Version 3-L (${bytes.length} > 53 bytes)`);
  }
  const bits: number[] = [];
  const pushBits = (val: number, len: number) => {
    for (let i = len - 1; i >= 0; i--) bits.push((val >> i) & 1);
  };
  pushBits(0b0100, 4); // Byte mode
  pushBits(bytes.length, 8);
  for (const b of bytes) pushBits(b, 8);

  const maxBits = DATA_CODEWORDS * 8;
  const term = Math.min(4, maxBits - bits.length);
  for (let i = 0; i < term; i++) bits.push(0);
  while (bits.length % 8 !== 0) bits.push(0);

  const codewords: number[] = [];
  for (let i = 0; i < bits.length; i += 8) {
    let v = 0;
    for (let j = 0; j < 8; j++) v = (v << 1) | bits[i + j];
    codewords.push(v);
  }
  const pads = [0xec, 0x11];
  let p = 0;
  while (codewords.length < DATA_CODEWORDS) {
    codewords.push(pads[p++ & 1]);
  }
  return codewords;
}

function maskCond(mask: number, r: number, c: number): boolean {
  switch (mask) {
    case 0: return (r + c) % 2 === 0;
    case 1: return r % 2 === 0;
    case 2: return c % 3 === 0;
    case 3: return (r + c) % 3 === 0;
    case 4: return (Math.floor(r / 2) + Math.floor(c / 3)) % 2 === 0;
    case 5: return ((r * c) % 2) + ((r * c) % 3) === 0;
    case 6: return (((r * c) % 2) + ((r * c) % 3)) % 2 === 0;
    case 7: return (((r + c) % 2) + ((r * c) % 3)) % 2 === 0;
    default: return false;
  }
}

function formatBits(mask: number): number {
  const data = (0b01 << 3) | (mask & 7); // ECL L = 01
  let rem = data << 10;
  for (let i = 4; i >= 0; i--) {
    if ((rem >> (i + 10)) & 1) rem ^= 0x537 << i;
  }
  return ((data << 10) | rem) ^ 0x5412;
}

function penaltyScore(m: boolean[][]): number {
  let score = 0;
  for (let r = 0; r < SIZE; r++) {
    let run = 1;
    for (let c = 1; c < SIZE; c++) {
      if (m[r][c] === m[r][c - 1]) {
        run++;
        if (run === 5) score += 3;
        else if (run > 5) score += 1;
      } else {
        run = 1;
      }
    }
  }
  for (let c = 0; c < SIZE; c++) {
    let run = 1;
    for (let r = 1; r < SIZE; r++) {
      if (m[r][c] === m[r - 1][c]) {
        run++;
        if (run === 5) score += 3;
        else if (run > 5) score += 1;
      } else {
        run = 1;
      }
    }
  }
  for (let r = 0; r < SIZE - 1; r++) {
    for (let c = 0; c < SIZE - 1; c++) {
      const v = m[r][c];
      if (v === m[r][c + 1] && v === m[r + 1][c] && v === m[r + 1][c + 1]) {
        score += 3;
      }
    }
  }
  return score;
}

export function encodeQrMatrix(text: string): boolean[][] {
  const data = encodeDataCodewords(text);
  const ec = rsRemainder(data, EC_CODEWORDS);
  const all = [...data, ...ec];

  const base: boolean[][] = Array.from({ length: SIZE }, () => new Array<boolean>(SIZE).fill(false));
  const isFunc: boolean[][] = Array.from({ length: SIZE }, () => new Array<boolean>(SIZE).fill(false));

  const setFunc = (r: number, c: number, dark: boolean) => {
    if (r >= 0 && r < SIZE && c >= 0 && c < SIZE) {
      base[r][c] = dark;
      isFunc[r][c] = true;
    }
  };

  // Finder patterns + separators
  const drawFinder = (tr: number, tc: number) => {
    for (let dr = -1; dr <= 7; dr++) {
      for (let dc = -1; dc <= 7; dc++) {
        const dist = Math.max(Math.abs(dr - 3), Math.abs(dc - 3));
        const dark = dist !== 2 && dist !== 4;
        setFunc(tr + dr, tc + dc, dark);
      }
    }
  };
  drawFinder(0, 0);
  drawFinder(0, SIZE - 7);
  drawFinder(SIZE - 7, 0);

  // Alignment pattern at (22, 22)
  for (let dr = -2; dr <= 2; dr++) {
    for (let dc = -2; dc <= 2; dc++) {
      const dark = Math.max(Math.abs(dr), Math.abs(dc)) !== 1;
      setFunc(22 + dr, 22 + dc, dark);
    }
  }

  // Timing patterns
  for (let i = 8; i < SIZE - 8; i++) {
    setFunc(6, i, i % 2 === 0);
    setFunc(i, 6, i % 2 === 0);
  }

  // Reserve format info + dark module
  for (let i = 0; i <= 8; i++) {
    if (i !== 6) {
      setFunc(8, i, false);
      setFunc(i, 8, false);
    }
  }
  for (let i = SIZE - 8; i < SIZE; i++) {
    setFunc(8, i, false);
    setFunc(i, 8, false);
  }
  setFunc(SIZE - 8, 8, true); // Dark module at (21, 8)

  // Place data + EC bits in zigzag order
  const bitStream: boolean[] = [];
  for (const cw of all) {
    for (let i = 7; i >= 0; i--) bitStream.push(((cw >> i) & 1) === 1);
  }
  let bi = 0;
  let upward = true;
  for (let right = SIZE - 1; right >= 1; right -= 2) {
    if (right === 6) right = 5;
    for (let step = 0; step < SIZE; step++) {
      const r = upward ? SIZE - 1 - step : step;
      for (let dx = 0; dx < 2; dx++) {
        const c = right - dx;
        if (!isFunc[r][c]) {
          base[r][c] = bi < bitStream.length ? bitStream[bi++] : false;
        }
      }
    }
    upward = !upward;
  }

  // Choose lowest-penalty mask
  let bestMask = 0;
  let bestScore = Infinity;
  let bestMatrix: boolean[][] = base;

  for (let mask = 0; mask < 8; mask++) {
    const m = base.map((row, r) =>
      row.map((val, c) => (isFunc[r][c] ? val : val !== maskCond(mask, r, c))),
    );
    const fb = formatBits(mask);
    const bit = (i: number) => ((fb >> i) & 1) === 1;

    // Copy 1 (around top-left finder)
    m[8][0] = bit(14); m[8][1] = bit(13); m[8][2] = bit(12);
    m[8][3] = bit(11); m[8][4] = bit(10); m[8][5] = bit(9);
    m[8][7] = bit(8);  m[8][8] = bit(7);  m[7][8] = bit(6);
    m[5][8] = bit(5);  m[4][8] = bit(4);  m[3][8] = bit(3);
    m[2][8] = bit(2);  m[1][8] = bit(1);  m[0][8] = bit(0);

    // Copy 2 (bottom-left + top-right)
    for (let i = 0; i < 7; i++) m[SIZE - 1 - i][8] = bit(14 - i);
    for (let i = 0; i < 8; i++) m[8][SIZE - 8 + i] = bit(7 - i);

    const sc = penaltyScore(m);
    if (sc < bestScore) {
      bestScore = sc;
      bestMask = mask;
      bestMatrix = m;
    }
  }
  void bestMask;
  return bestMatrix;
}

export function renderQrSvg(text: string, pixelSize = 240): string {
  const m = encodeQrMatrix(text);
  const quiet = 4;
  const dim = SIZE + quiet * 2;
  const rects: string[] = [];
  for (let r = 0; r < SIZE; r++) {
    for (let c = 0; c < SIZE; c++) {
      if (m[r][c]) {
        rects.push(`<rect x="${c + quiet}" y="${r + quiet}" width="1" height="1"/>`);
      }
    }
  }
  return [
    `<svg xmlns="http://www.w3.org/2000/svg" width="${pixelSize}" height="${pixelSize}" viewBox="0 0 ${dim} ${dim}" shape-rendering="crispEdges">`,
    `<rect width="${dim}" height="${dim}" fill="#ffffff"/>`,
    `<g fill="#000000">${rects.join('')}</g>`,
    `</svg>`,
  ].join('');
}
