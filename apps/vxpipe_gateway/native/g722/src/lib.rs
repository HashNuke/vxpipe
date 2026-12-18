#![forbid(unsafe_code)]
//! Stateful ITU G.722 at 64 kb/s, 16 kHz mono. One octet per sample pair.
// Fixed-point algorithm and tables adapted from the sibling Elixir implementation
// and SpanDSP g722.c, Copyright (C) 2005 Steve Underwood. LGPL-2.1-only.

const THRESHOLDS: [i32; 30] = [
    0, 35, 72, 110, 150, 190, 233, 276, 323, 370, 422, 473, 530, 587, 650, 714, 786, 858, 940,
    1023, 1121, 1219, 1339, 1458, 1612, 1765, 1980, 2195, 2557, 2919,
];
const SCALE: [i32; 32] = [
    2048, 2093, 2139, 2186, 2233, 2282, 2332, 2383, 2435, 2489, 2543, 2599, 2656, 2714, 2774, 2834,
    2896, 2960, 3025, 3091, 3158, 3228, 3298, 3371, 3444, 3520, 3597, 3676, 3756, 3838, 3922, 4008,
];
const HIGH: [i32; 4] = [-7408, -1616, 7408, 1616];
const COARSE: [i32; 16] = [
    0, -20456, -12896, -8968, -6288, -4240, -2584, -1200, 20456, 12896, 8968, 6288, 4240, 2584,
    1200, 0,
];
const WEIGHTS: [i32; 16] = [
    -60, 3042, 1198, 538, 334, 172, 58, -30, 3042, 1198, 538, 334, 172, 58, -30, -60,
];
const FINE: [i32; 64] = [
    -136, -136, -136, -136, -24808, -21904, -19008, -16704, -14984, -13512, -12280, -11192, -10232,
    -9360, -8576, -7856, -7192, -6576, -6000, -5456, -4944, -4464, -4008, -3576, -3168, -2776,
    -2400, -2032, -1688, -1360, -1040, -728, 24808, 21904, 19008, 16704, 14984, 13512, 12280,
    11192, 10232, 9360, 8576, 7856, 7192, 6576, 6000, 5456, 4944, 4464, 4008, 3576, 3168, 2776,
    2400, 2032, 1688, 1360, 1040, 728, 432, 136, -432, -136,
];

fn sat(x: i32) -> i32 {
    x.clamp(-32768, 32767)
}
fn signed(x: i32, y: i32, value: i32) -> i32 {
    if x ^ y < 0 {
        -value
    } else {
        value
    }
}
fn magnitude(x: i32) -> i32 {
    x ^ (x >> 31)
}
fn product(a: i32, b: i32) -> i32 {
    (a * b) >> 15
}

#[derive(Default)]
struct Band {
    step: i32,
    log: i32,
    prediction: i32,
    zeros: i32,
    previous: i32,
    partial: [i32; 2],
    poles: [i32; 2],
    errors: [i32; 6],
    taps: [i32; 6],
}

impl Band {
    fn advance(&mut self, quantized: i32, weight: i32, base: i32) {
        let diff = product(quantized, self.step);
        self.log = (((self.log * 127) >> 7) + weight).clamp(0, (base + 1) * 2048);
        let mantissa = SCALE[((self.log >> 6) & 31) as usize];
        let exponent = base - (self.log >> 11);
        self.step = 4 * if exponent < 0 {
            mantissa << -exponent
        } else {
            mantissa >> exponent
        };

        let reconstructed = sat(self.prediction + diff);
        let partial = sat(self.zeros + diff);
        let cross = signed(partial, self.partial[0], -sat(self.poles[0] * 4)).min(32767) >> 7;
        let second =
            (signed(partial, self.partial[1], 128) + cross + product(self.poles[1], 32512))
                .clamp(-12288, 12288);
        let first = (signed(partial, self.partial[0], 192) + product(self.poles[0], 32640))
            .clamp(second - 15360, 15360 - second);
        let poles =
            sat(product(first, sat(2 * reconstructed)) + product(second, sat(2 * self.previous)));
        self.poles = [first, second];
        self.partial = [partial, self.partial[0]];
        self.previous = reconstructed;

        let gain = if diff == 0 { 0 } else { 128 };
        let mut next = diff;
        let mut sum = 0;
        for (tap, delay) in self.taps.iter_mut().zip(&mut self.errors) {
            *tap = sat(product(*tap, 32640) + signed(diff, *delay, gain));
            sum += product(*tap, sat(next * 2));
            std::mem::swap(&mut next, delay);
        }
        self.zeros = sat(sum);
        self.prediction = sat(poles + self.zeros);
    }
}

#[derive(Default)]
struct Filter([i32; 12]);
impl Filter {
    fn push(&mut self, sample: i32, reverse: bool) -> i32 {
        const QMF: [i32; 12] = [3, -11, 12, 32, -210, 951, 3876, -805, 362, -156, 53, -11];
        self.0.copy_within(1.., 0);
        self.0[11] = sample;
        self.0
            .iter()
            .enumerate()
            .map(|(i, x)| x * QMF[if reverse { 11 - i } else { i }])
            .sum()
    }
}

struct Stream {
    low: Band,
    high: Band,
    x: Filter,
    y: Filter,
}
impl Default for Stream {
    fn default() -> Self {
        Self {
            low: Band {
                step: 32,
                ..Band::default()
            },
            high: Band {
                step: 8,
                ..Band::default()
            },
            x: Filter::default(),
            y: Filter::default(),
        }
    }
}
impl Stream {
    fn advance(&mut self, lo: usize, hi: usize) {
        let coarse = lo >> 2;
        self.low.advance(COARSE[coarse], WEIGHTS[coarse], 8);
        self.high
            .advance(HIGH[hi], if hi & 1 == 0 { 798 } else { -214 }, 10);
    }
}

/// Keep one encoder per continuous outbound stream.
#[derive(Default)]
pub struct Encoder(Stream);
impl Encoder {
    pub fn encode(&mut self, a: i16, b: i16) -> u8 {
        let s = &mut self.0;
        let odd = s.x.push(a.into(), false);
        let even = s.y.push(b.into(), true);
        let l = sat(((even + odd) >> 14) - s.low.prediction);
        let h = sat(((even - odd) >> 14) - s.high.prediction);
        let i = 1 + THRESHOLDS[1..].partition_point(|t| ((t * s.low.step) >> 12) <= magnitude(l));
        let lo = if l >= 0 {
            62 - i
        } else if i <= 2 {
            64 - i
        } else {
            34 - i
        };
        let hi = usize::from(h >= 0) * 2 + usize::from(magnitude(h) < ((564 * s.high.step) >> 12));
        s.advance(lo, hi);
        ((hi << 6) | lo) as u8
    }
}

/// Feed authenticated packets in playout order.
#[derive(Default)]
pub struct Decoder(Stream);
impl Decoder {
    pub fn decode(&mut self, code: u8) -> [i16; 2] {
        let s = &mut self.0;
        let lo = usize::from(code & 63);
        let hi = usize::from(code >> 6);
        let l = (s.low.prediction + product(s.low.step, FINE[lo])).clamp(-16384, 16383);
        let h = (s.high.prediction + product(s.high.step, HIGH[hi])).clamp(-16384, 16383);
        s.advance(lo, hi);
        // Match SpanDSP 0.0.6's signed narrowing at the synthesis boundary.
        [
            (s.y.push(l - h, true) >> 11) as i16,
            (s.x.push(l + h, false) >> 11) as i16,
        ]
    }
}
