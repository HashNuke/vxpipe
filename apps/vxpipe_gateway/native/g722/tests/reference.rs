use g722::{Decoder, Encoder};
#[test]
fn continuous_stream_matches_spandsp() {
    let mut encoder = Encoder::default();
    let mut decoder = Decoder::default();
    let mut seed = 0xabcdef12_u32;
    let mut sample = || {
        seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
        (seed >> 16) as i16
    };
    let mut enc_hash = 0xcbf29ce484222325_u64;
    let mut dec_hash = enc_hash;
    for _ in 0..16000 {
        let wire = encoder.encode(sample(), sample());
        enc_hash = (enc_hash ^ u64::from(wire)).wrapping_mul(1099511628211);
        for byte in decoder.decode(wire).into_iter().flat_map(i16::to_le_bytes) {
            dec_hash = (dec_hash ^ u64::from(byte)).wrapping_mul(1099511628211);
        }
    }
    assert_eq!(enc_hash, 0xba27c52b74688daf);
    assert_eq!(dec_hash, 0xa8a071403cc883b1);
}
