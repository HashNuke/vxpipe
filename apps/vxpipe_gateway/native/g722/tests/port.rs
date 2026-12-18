use std::io::Write;
use std::process::{Command, Output, Stdio};

fn exchange(input: &[u8]) -> Output {
    let mut child = Command::new(env!("CARGO_BIN_EXE_sip_g722"))
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    child.stdin.take().unwrap().write_all(input).unwrap();
    child.wait_with_output().unwrap()
}

#[test]
fn rejects_partial_frames_and_unknown_operations_without_emitting_audio() {
    for data in [vec![b'X'], vec![b'E'; 640], vec![b'D'; 160]] {
        let response = exchange(&data);
        assert!(!response.status.success());
        assert_eq!(response.stdout, b"R");
    }
}

#[test]
fn duplex_frames_are_exact_and_a_new_process_has_fresh_predictors() {
    let mut encode = vec![b'E'];
    encode.extend((0..640).map(|i| i as u8));
    let mut decode = vec![b'D'];
    decode.extend(0..160);
    let duplex = exchange(
        &[
            encode.clone(),
            decode.clone(),
            encode.clone(),
            decode.clone(),
        ]
        .concat(),
    );
    assert!(duplex.status.success());
    assert!(duplex.stderr.is_empty());
    assert_eq!(duplex.stdout.len(), 1601);
    assert_eq!(duplex.stdout[0], b'R');
    let encoded = exchange(&encode.repeat(2));
    let decoded = exchange(&decode.repeat(2));
    for n in 0..2 {
        let at = 1 + 800 * n;
        assert_eq!(
            &duplex.stdout[at..at + 160],
            &encoded.stdout[1 + 160 * n..161 + 160 * n]
        );
        assert_eq!(
            &duplex.stdout[at + 160..at + 800],
            &decoded.stdout[1 + 640 * n..641 + 640 * n]
        );
    }
}
