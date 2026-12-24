// Tests for dotnet::transcript (#93).

use mink_runtime::dotnet::transcript::{
    DEFAULT_MAX_COMPLETED_OPERATIONS, DEFAULT_MAX_TRANSCRIPT_BYTES, DEFAULT_MAX_TRANSCRIPT_LINES,
    LineAssembler, MAX_SINGLE_LINE_BYTES, OperationTranscript, OutputStreamKind, TranscriptStore,
};

const LINE_CAP_NOTICE: &str =
    "Earlier output omitted — transcript exceeded the 4,096-line cap. Recent output and final outcome are kept.";
const BYTE_CAP_NOTICE: &str =
    "Earlier output omitted — transcript exceeded the 2 MB cap. Recent output and final outcome are kept.";

#[test]
fn constants_match_expected_caps() {
    assert_eq!(DEFAULT_MAX_TRANSCRIPT_LINES, 4096);
    assert_eq!(DEFAULT_MAX_TRANSCRIPT_BYTES, 2 * 1024 * 1024);
    assert_eq!(DEFAULT_MAX_COMPLETED_OPERATIONS, 32);
    assert_eq!(MAX_SINGLE_LINE_BYTES, 16 * 1024);
}

#[test]
fn assembler_splits_lines_and_reports_none_on_clean_eof() {
    let mut assembler = LineAssembler::new();
    assert_eq!(assembler.push_chunk(b"hello\nworld\n"), vec!["hello", "world"]);
    assert_eq!(assembler.finish(), None);
}

#[test]
fn assembler_handles_crlf_across_chunk_boundaries() {
    let mut assembler = LineAssembler::default();
    assert!(assembler.push_chunk(b"first\r").is_empty());
    assert_eq!(
        assembler.push_chunk(b"\nsecond\r\nthird"),
        vec!["first", "second"]
    );
    assert_eq!(assembler.finish(), Some("third".to_string()));
    assert_eq!(assembler.finish(), None);
}

#[test]
fn assembler_preserves_blank_lines_but_not_a_trailing_phantom_line() {
    let mut assembler = LineAssembler::new();
    assert_eq!(
        assembler.push_chunk(b"a\n\nb\n\n"),
        vec!["a", "", "b", ""]
    );
    assert_eq!(assembler.finish(), None);

    let mut only_newline = LineAssembler::new();
    assert_eq!(only_newline.push_chunk(b"\n"), vec![""]);
    assert_eq!(only_newline.finish(), None);
}

#[test]
fn assembler_strips_cr_from_final_partial_line() {
    let mut assembler = LineAssembler::new();
    assert!(assembler.push_chunk(b"tail\r").is_empty());
    assert_eq!(assembler.finish(), Some("tail".to_string()));
}

#[test]
fn assembler_assembles_utf8_split_across_chunk_boundaries() {
    let text = "héllo 😀 café";
    let bytes = text.as_bytes();
    let mut assembler = LineAssembler::new();
    let mut emitted = Vec::new();
    for byte in bytes {
        emitted.extend(assembler.push_chunk(std::slice::from_ref(byte)));
    }
    assert!(emitted.is_empty());
    assert_eq!(assembler.finish(), Some(text.to_string()));

    // Same multi-byte character split right before the newline terminator.
    let mut assembler = LineAssembler::new();
    let mut emitted = Vec::new();
    emitted.extend(assembler.push_chunk(b"prefix \xF0\x9F"));
    emitted.extend(assembler.push_chunk(b"\x98\x80\r"));
    emitted.extend(assembler.push_chunk(b"\nsuffix\n"));
    assert_eq!(emitted, vec!["prefix 😀", "suffix"]);
    assert_eq!(assembler.finish(), None);
}

#[test]
fn assembler_replaces_invalid_utf8_lossily_without_panicking() {
    let mut assembler = LineAssembler::new();
    let lines = assembler.push_chunk(b"bad \xFF byte\n");
    assert_eq!(lines.len(), 1);
    assert_eq!(lines[0], "bad \u{FFFD} byte");

    let mut assembler = LineAssembler::new();
    assert!(assembler.push_chunk(b"truncated \xE2\x82").is_empty());
    let tail = assembler.finish().expect("partial line flushed");
    assert!(tail.starts_with("truncated "));
    assert!(tail.contains('\u{FFFD}'));
}

#[test]
fn assembler_bounds_a_very_long_line_but_keeps_following_lines() {
    let long_line = vec![b'a'; MAX_SINGLE_LINE_BYTES * 2 + 123];
    let mut input = long_line.clone();
    input.extend_from_slice(b"\nnext line\n");

    let mut assembler = LineAssembler::new();
    let mut lines = assembler.push_chunk(&input);
    lines.extend(assembler.finish());

    let next = lines.pop().expect("following line preserved");
    assert_eq!(next, "next line");
    let chunks: Vec<String> = lines;
    assert!(chunks.len() >= 3);
    assert!(chunks.iter().all(|line| line.len() <= MAX_SINGLE_LINE_BYTES));
    let joined: String = chunks.iter().map(String::as_str).collect();
    assert_eq!(joined.len(), long_line.len());
    assert!(joined.bytes().all(|byte| byte == b'a'));
}

#[test]
fn assembler_long_line_flushes_without_dropping_split_utf8_characters() {
    // 'é' is two bytes, so an odd byte cap would fall inside a character.
    let count = MAX_SINGLE_LINE_BYTES / 2 + 1;
    let text: String = std::iter::repeat_n('é', count).collect();
    let mut input = text.as_bytes().to_vec();
    input.extend_from_slice(b"\nafter\n");

    let mut assembler = LineAssembler::new();
    let mut lines = assembler.push_chunk(&input);
    lines.extend(assembler.finish());

    assert_eq!(lines.pop().as_deref(), Some("after"));
    assert!(lines.len() >= 2);
    assert!(lines.iter().all(|line| line.len() <= MAX_SINGLE_LINE_BYTES));
    assert!(lines.iter().all(|line| !line.contains('\u{FFFD}')));
    let joined: String = lines.concat();
    assert_eq!(joined, text);
}

#[test]
fn operation_transcript_records_streams_and_monotonic_sequence() {
    let mut transcript = OperationTranscript::new(42);
    let first = transcript.append_line(OutputStreamKind::Stdout, "one".to_string());
    let second = transcript.append_line(OutputStreamKind::Stderr, "two".to_string());
    assert_eq!(first.seq, 1);
    assert_eq!(first.stream, OutputStreamKind::Stdout);
    assert_eq!(first.text, "one");
    assert_eq!(second.seq, 2);
    assert_eq!(second.stream, OutputStreamKind::Stderr);
    assert_eq!(second.text, "two");

    let snapshot = transcript.snapshot();
    assert_eq!(snapshot.operation_id, 42);
    assert_eq!(snapshot.total_lines_seen, 2);
    assert_eq!(snapshot.omitted_lines, 0);
    assert_eq!(snapshot.omitted_bytes, 0);
    assert!(!snapshot.is_truncated);
    assert_eq!(snapshot.truncation_notice, None);
    assert_eq!(snapshot.final_outcome, None);
    assert_eq!(
        snapshot.lines,
        vec![
            mink_runtime::dotnet::transcript::TranscriptLine {
                seq: 1,
                stream: OutputStreamKind::Stdout,
                text: "one".to_string(),
            },
            mink_runtime::dotnet::transcript::TranscriptLine {
                seq: 2,
                stream: OutputStreamKind::Stderr,
                text: "two".to_string(),
            },
        ]
    );
    assert!(!transcript.is_truncated());
    assert_eq!(transcript.omitted_lines(), 0);
    assert_eq!(transcript.truncation_notice(), None);
}

#[test]
fn operation_transcript_evicts_oldest_lines_at_custom_line_cap_and_keeps_outcome() {
    let mut transcript = OperationTranscript::with_limits(7, 3, 1024);
    for index in 1..=5 {
        transcript.append_line(OutputStreamKind::Stdout, format!("line {index}"));
    }
    transcript.set_final_outcome("Build succeeded.".to_string());

    let snapshot = transcript.snapshot();
    assert_eq!(snapshot.lines.len(), 3);
    assert_eq!(
        snapshot.lines.iter().map(|line| line.seq).collect::<Vec<_>>(),
        vec![3, 4, 5]
    );
    assert_eq!(
        snapshot
            .lines
            .iter()
            .map(|line| line.text.as_str())
            .collect::<Vec<_>>(),
        vec!["line 3", "line 4", "line 5"]
    );
    assert_eq!(snapshot.total_lines_seen, 5);
    assert_eq!(snapshot.omitted_lines, 2);
    // "line 1" and "line 2" are 12 bytes together.
    assert_eq!(snapshot.omitted_bytes, 12);
    assert!(snapshot.is_truncated);
    let notice = snapshot.truncation_notice.expect("truncation notice");
    assert!(notice.contains("3-line cap"));
    assert!(notice.contains("Recent output and final outcome are kept."));
    assert_eq!(snapshot.final_outcome.as_deref(), Some("Build succeeded."));
    assert!(transcript.is_truncated());
    assert_eq!(transcript.omitted_lines(), 2);
    assert_eq!(transcript.truncation_notice(), Some(notice.as_str()));
}

#[test]
fn operation_transcript_uses_exact_default_line_cap_notice() {
    let mut transcript = OperationTranscript::new(1);
    for index in 0..DEFAULT_MAX_TRANSCRIPT_LINES + 1 {
        transcript.append_line(OutputStreamKind::Stdout, format!("{index}"));
    }
    let snapshot = transcript.snapshot();
    assert_eq!(snapshot.lines.len(), DEFAULT_MAX_TRANSCRIPT_LINES);
    assert_eq!(snapshot.lines[0].seq, 2);
    assert_eq!(snapshot.total_lines_seen, DEFAULT_MAX_TRANSCRIPT_LINES as u64 + 1);
    assert_eq!(snapshot.omitted_lines, 1);
    assert_eq!(snapshot.omitted_bytes, 1);
    assert!(snapshot.is_truncated);
    assert_eq!(snapshot.truncation_notice.as_deref(), Some(LINE_CAP_NOTICE));
}

#[test]
fn operation_transcript_uses_exact_default_byte_cap_notice() {
    let mut transcript = OperationTranscript::new(2);
    let chunk = "x".repeat(1_500_000);
    transcript.append_line(OutputStreamKind::Stdout, chunk.clone());
    transcript.append_line(OutputStreamKind::Stdout, chunk.clone());

    let snapshot = transcript.snapshot();
    assert_eq!(snapshot.lines.len(), 1);
    assert_eq!(snapshot.lines[0].seq, 2);
    assert_eq!(snapshot.total_lines_seen, 2);
    assert_eq!(snapshot.omitted_lines, 1);
    assert_eq!(snapshot.omitted_bytes, chunk.len() as u64);
    assert!(snapshot.is_truncated);
    assert_eq!(snapshot.truncation_notice.as_deref(), Some(BYTE_CAP_NOTICE));
}

#[test]
fn operation_transcript_byte_cap_evicts_oldest_lines_and_combines_custom_notice() {
    let mut transcript = OperationTranscript::with_limits(3, 3, 9);
    transcript.append_line(OutputStreamKind::Stdout, "aaaa".to_string());
    transcript.append_line(OutputStreamKind::Stdout, "bbbb".to_string());
    transcript.append_line(OutputStreamKind::Stdout, "c".to_string());
    transcript.append_line(OutputStreamKind::Stdout, "ddddd".to_string());

    let snapshot = transcript.snapshot();
    assert_eq!(snapshot.lines.len(), 2);
    assert_eq!(
        snapshot
            .lines
            .iter()
            .map(|line| line.text.as_str())
            .collect::<Vec<_>>(),
        vec!["c", "ddddd"]
    );
    assert_eq!(snapshot.omitted_lines, 2);
    assert_eq!(snapshot.omitted_bytes, 8);
    let notice = snapshot.truncation_notice.expect("notice");
    assert!(notice.contains("3-line cap"), "{notice}");
    assert!(notice.contains("9-byte cap"), "{notice}");
    assert!(notice.ends_with("Recent output and final outcome are kept."));
}

#[test]
fn operation_transcript_keeps_oversized_single_line_and_evicts_it_later() {
    let mut transcript = OperationTranscript::with_limits(5, 5, 5);
    let oversized = transcript.append_line(OutputStreamKind::Stdout, "0123456789".to_string());
    assert_eq!(oversized.seq, 1);
    let snapshot = transcript.snapshot();
    assert_eq!(snapshot.lines.len(), 1);
    assert_eq!(snapshot.lines[0].text, "0123456789");
    assert_eq!(snapshot.omitted_lines, 0);
    assert_eq!(snapshot.omitted_bytes, 0);
    assert!(snapshot.is_truncated);
    assert!(snapshot
        .truncation_notice
        .as_deref()
        .is_some_and(|notice| notice.contains("5-byte cap")));

    transcript.set_final_outcome("done".to_string());
    transcript.append_line(OutputStreamKind::Stdout, "z".to_string());
    let snapshot = transcript.snapshot();
    assert_eq!(snapshot.lines.len(), 1);
    assert_eq!(snapshot.lines[0].seq, 2);
    assert_eq!(snapshot.lines[0].text, "z");
    assert_eq!(snapshot.omitted_lines, 1);
    assert_eq!(snapshot.omitted_bytes, 10);
    assert_eq!(snapshot.final_outcome.as_deref(), Some("done"));
}

#[test]
fn operation_transcript_zero_line_limit_drops_lines_with_notice() {
    let mut transcript = OperationTranscript::with_limits(9, 0, 64);
    let line = transcript.append_line(OutputStreamKind::Stdout, "hello".to_string());
    assert_eq!(line.seq, 1);
    let snapshot = transcript.snapshot();
    assert!(snapshot.lines.is_empty());
    assert_eq!(snapshot.total_lines_seen, 1);
    assert_eq!(snapshot.omitted_lines, 1);
    assert_eq!(snapshot.omitted_bytes, 5);
    assert!(snapshot.is_truncated);
    assert!(snapshot.truncation_notice.is_some());
}

#[test]
fn store_keeps_active_transcripts_and_evicts_completed_fifo() {
    let mut store = TranscriptStore::with_limits(10, 1024, 2);
    for id in 1..=4 {
        store.create_operation(id);
        store.append_line(id, OutputStreamKind::Stdout, format!("out {id}"));
    }
    // Four active operations are never evicted.
    assert_eq!(store.operation_ids(), vec![1, 2, 3, 4]);

    store.mark_completed(1, "done 1".to_string());
    store.mark_completed(2, "done 2".to_string());
    assert!(store.snapshot(1).is_some());
    assert!(store.snapshot(2).is_some());

    store.mark_completed(3, "done 3".to_string());
    assert!(store.snapshot(1).is_none());
    assert_eq!(
        store.snapshot(2).unwrap().final_outcome.as_deref(),
        Some("done 2")
    );
    assert_eq!(
        store.snapshot(3).unwrap().final_outcome.as_deref(),
        Some("done 3")
    );
    // Operation 4 is still active and untouched.
    assert_eq!(store.operation_ids(), vec![2, 3, 4]);

    store.mark_completed(4, "done 4".to_string());
    assert!(store.snapshot(2).is_none());
    assert_eq!(store.operation_ids(), vec![3, 4]);
}

#[test]
fn store_append_returns_live_truncation_metadata() {
    let mut store = TranscriptStore::with_limits(2, 1024, 4);
    store.create_operation(5);
    let first = store
        .append_line(5, OutputStreamKind::Stdout, "a".to_string())
        .expect("operation exists");
    assert_eq!(first.0.seq, 1);
    assert!(!first.1);
    assert_eq!(first.2, 0);
    assert_eq!(first.3, None);

    store
        .append_line(5, OutputStreamKind::Stdout, "b".to_string())
        .expect("operation exists");
    let third = store
        .append_line(5, OutputStreamKind::Stderr, "c".to_string())
        .expect("operation exists");
    assert_eq!(third.0.seq, 3);
    assert_eq!(third.0.stream, OutputStreamKind::Stderr);
    assert!(third.1);
    assert_eq!(third.2, 1);
    assert_eq!(
        third.3.as_deref(),
        store.snapshot(5).unwrap().truncation_notice.as_deref()
    );

    assert!(store
        .append_line(999, OutputStreamKind::Stdout, "unknown".to_string())
        .is_none());
}

#[test]
fn store_preserves_final_outcome_when_switching_transcripts_and_removing() {
    let mut store = TranscriptStore::new();
    store.create_operation(10);
    store.append_line(10, OutputStreamKind::Stdout, "part 1".to_string());
    store.mark_completed(10, "Outcome A".to_string());

    store.create_operation(11);
    store.append_line(11, OutputStreamKind::Stdout, "part 2".to_string());
    store.mark_completed(11, "Outcome B".to_string());

    assert_eq!(
        store.snapshot(10).unwrap().final_outcome.as_deref(),
        Some("Outcome A")
    );
    assert_eq!(
        store.snapshot(11).unwrap().final_outcome.as_deref(),
        Some("Outcome B")
    );

    store.remove_operation(10);
    assert!(store.snapshot(10).is_none());
    assert!(store.operation_ids().iter().all(|&id| id != 10));
    assert!(store
        .append_line(10, OutputStreamKind::Stdout, "late".to_string())
        .is_none());
    assert_eq!(
        store.snapshot(11).unwrap().final_outcome.as_deref(),
        Some("Outcome B")
    );
    // Completing an unknown operation is ignored, not a panic.
    store.mark_completed(999, "ignored".to_string());
    assert!(store.snapshot(999).is_none());
}
