#![forbid(unsafe_code)]

// One duplex predictor pair for the lifetime of a SIP owner. Each operation
// consumes exactly 20 ms. EOF, a truncated frame or an invalid opcode is fatal.
use g722::{Decoder, Encoder};
use std::io::{self, Read, Write};

fn main() -> io::Result<()> {
    let mut input = io::stdin().lock();
    let mut output = io::stdout().lock();
    let mut encoder = Encoder::default();
    let mut decoder = Decoder::default();
    let mut wire = [0; 160];
    let mut pcm = [0; 640];
    let mut op = [0];

    output.write_all(b"R")?;
    output.flush()?;
    while input.read(&mut op)? != 0 {
        match op[0] {
            b'E' => {
                input.read_exact(&mut pcm)?;
                for (pair, byte) in pcm.as_chunks::<4>().0.iter().zip(&mut wire) {
                    let a = i16::from_le_bytes([pair[0], pair[1]]);
                    let b = i16::from_le_bytes([pair[2], pair[3]]);
                    *byte = encoder.encode(a, b);
                }
                output.write_all(&wire)?;
            }
            b'D' => {
                input.read_exact(&mut wire)?;
                for (pair, byte) in pcm.as_chunks_mut::<4>().0.iter_mut().zip(wire) {
                    let [a, b] = decoder.decode(byte);
                    pair[..2].copy_from_slice(&a.to_le_bytes());
                    pair[2..].copy_from_slice(&b.to_le_bytes());
                }
                output.write_all(&pcm)?;
            }
            _ => return Err(io::ErrorKind::InvalidData.into()),
        }
        output.flush()?;
    }
    Ok(())
}
