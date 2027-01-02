use std::fs;
use std::io::{Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant};

use mink_runtime::debug::diagnostics_ipc::{
    DecodedCounterSample, DecodedGcEvent, EVENTPIPE_COLLECT_TRACING2, EVENTPIPE_COMMAND_SET,
    EVENTPIPE_STOP_TRACING, EventPipeProviderConfig, GcEventKind, IpcResponse,
    NETTRACE_FORMAT, NettraceStreamParser, TelemetryCollector, build_collect_tracing2_payload,
    build_ipc_header, build_stop_tracing_payload, connect_and_start_eventpipe_for_pid_in,
    decode_event_counter_payload, decode_event_counters, decode_gc_events,
    find_diagnostic_socket, find_diagnostic_socket_in, parse_nettrace, read_ipc_response,
    send_stop_tracing,
};
use mink_runtime::debug::events_timeline::{EventsTimelineStore, TimelineQueryResult};
use mink_runtime::debug::memory_snapshot::{
    HeapSnapshotEdge, HeapSnapshotObject, HeapSnapshotRoot, MemorySnapshotManager,
};
use mink_runtime::debug::model::{
    CpuFrameSourceUnavailableReason, DiagnosticEventCategory, DiagnosticTelemetrySample,
};
use mink_runtime::debug::profiler::{
    CpuProfiler, RawCpuSample, RawProfileFrame, UNRESOLVED_FRAME_LABEL,
};

static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(label: &str) -> Self {
        let id = NEXT_TEMP.fetch_add(1, Ordering::Relaxed);
        // Darwin's Unix socket path limit also applies to nested test fixtures.
        let path = PathBuf::from("/tmp").join(format!(
            "mink-diag-test-{label}-{}-{id}",
            std::process::id()
        ));
        fs::create_dir_all(&path).expect("create temp dir");
        Self { path }
    }

    fn path(&self) -> &Path {
        &self.path
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.path);
    }
}

fn leave_stale_socket(path: &Path) {
    for _ in 0..100 {
        let _ = fs::remove_file(path);
        drop(UnixListener::bind(path).unwrap());
        if UnixStream::connect(path).is_err() {
            return;
        }
        thread::sleep(Duration::from_millis(2));
    }
    panic!("could not leave a stale socket at {}", path.display());
}

#[test]
fn events_timeline_bounds_eviction_filters_and_sessions() {
    let mut store = EventsTimelineStore::new(5);
    assert_eq!(store.max_capacity(), 5);
    store.start_session(1, 1_000);
    for index in 0..8u64 {
        let category = match index % 4 {
            0 => DiagnosticEventCategory::Breakpoint,
            1 => DiagnosticEventCategory::Step,
            2 => DiagnosticEventCategory::Exception,
            _ => DiagnosticEventCategory::Output,
        };
        let event = store.record_event_with_context(
            1,
            1_000 + index * 100,
            category,
            format!("Event {index}"),
            if index == 7 {
                "Debug.WriteLine highlighted".to_string()
            } else {
                format!("detail {index}")
            },
            Some("/workspace/Program.cs".to_string()),
            Some((index as u32) + 1),
            if index == 7 { Some(42) } else { None },
            Some(index * 10),
        );
        assert_eq!(event.id, index + 1);
        assert_eq!(event.relative_ms, index * 100);
    }

    assert_eq!(store.session_event_count(1), 5);
    assert_eq!(store.session_evicted_count(1), 3);
    assert_eq!(store.session_retained_from_ms(1), Some(300));

    let all = store.query(1, None, None, None);
    assert_eq!(all.events.len(), 5);
    assert_eq!(all.evicted_count, 3);
    assert_eq!(all.retained_from_ms, Some(300));
    assert_eq!(
        all.events.iter().map(|event| event.id).collect::<Vec<_>>(),
        vec![4, 5, 6, 7, 8]
    );
    assert!(all.events.windows(2).all(|pair| pair[0].timestamp_ms <= pair[1].timestamp_ms));

    let filtered = store.query(
        1,
        Some(&[DiagnosticEventCategory::Output]),
        Some("DEBUG.WRITE"),
        None,
    );
    assert_eq!(filtered.events.len(), 1);
    assert_eq!(filtered.events[0].id, 8);
    assert_eq!(filtered.evicted_count, 3);

    let ranged = store.query(1, None, None, Some((400, 600)));
    assert_eq!(
        ranged.events.iter().map(|event| event.id).collect::<Vec<_>>(),
        vec![5, 6, 7]
    );
    assert_eq!(store.query(1, Some(&[]), None, None).events.len(), 0);

    // Session partitioning: another session starts empty and has its own ids.
    assert_eq!(store.query(2, None, None, None), TimelineQueryResult::default());
    store.start_session(2, 5_000);
    let other = store.record_event(
        2,
        5_050,
        DiagnosticEventCategory::Lifecycle,
        "Start",
        "Launched",
    );
    assert_eq!(other.id, 1);
    assert_eq!(other.relative_ms, 50);
    assert_eq!(store.query(2, None, None, None).events.len(), 1);
    assert_eq!(store.query(1, None, None, None).events.len(), 5);

    store.clear_session(1);
    assert_eq!(store.query(1, None, None, None), TimelineQueryResult::default());
    assert_eq!(store.query(2, None, None, None).events.len(), 1);
}

#[test]
fn timeline_links_snapshots_and_clears_evicted_links() {
    let mut store = EventsTimelineStore::new(10);
    store.start_session(4, 1_000);
    let stop = store.record_event(
        4,
        1_100,
        DiagnosticEventCategory::Breakpoint,
        "Breakpoint hit",
        "Paused",
    );
    assert_eq!(stop.snapshot_id, None);
    let other = store.record_event(
        4,
        1_200,
        DiagnosticEventCategory::Step,
        "Step",
        "Next",
    );
    assert!(store.link_snapshot(4, stop.id, 9));
    assert!(!store.link_snapshot(4, 999, 9));
    let linked = store.query(4, None, None, None);
    assert_eq!(
        linked
            .events
            .iter()
            .find(|event| event.id == stop.id)
            .unwrap()
            .snapshot_id,
        Some(9)
    );
    assert_eq!(store.clear_snapshot_links(4, 9), 1);
    assert_eq!(store.clear_snapshot_links(4, 9), 0);
    let cleared = store.query(4, None, None, None);
    assert!(cleared.events.iter().all(|event| event.snapshot_id.is_none()));
    assert!(cleared.events.iter().any(|event| event.id == other.id));
}

#[test]
fn timeline_reports_the_retained_output_range_apart_from_other_events() {
    let mut store = EventsTimelineStore::with_budgets(2, 2);
    store.start_session(1, 0);
    store.record_event(1, 5, DiagnosticEventCategory::Lifecycle, "start", "");
    for at in [10, 20] {
        store.record_event(1, at, DiagnosticEventCategory::Output, "line", "");
    }
    assert_eq!(store.query(1, None, None, None).output_retained_from_ms, None);

    store.record_event(1, 30, DiagnosticEventCategory::Output, "line", "");
    let result = store.query(1, None, None, None);
    assert_eq!(result.output_retained_from_ms, Some(20));
    assert_eq!((result.evicted_count, result.output_evicted_count), (1, 1));
    assert_eq!(result.retained_from_ms, Some(5));

    for at in [40, 50] {
        store.record_event(1, at, DiagnosticEventCategory::Lifecycle, "stop", "");
    }
    let result = store.query(1, None, None, None);
    assert_eq!((result.evicted_count, result.output_evicted_count), (2, 1));
    assert_eq!(result.retained_from_ms, Some(20));
}

#[test]
fn timeline_preserves_chronological_order_for_late_events_and_all_categories() {
    let mut store = EventsTimelineStore::new(10);
    store.start_session(9, 1_000);
    for category in [
        DiagnosticEventCategory::Lifecycle,
        DiagnosticEventCategory::GarbageCollection,
        DiagnosticEventCategory::MemorySnapshot,
        DiagnosticEventCategory::HotReload,
    ] {
        store.record_event(9, 1_100, category, "t", "d");
    }
    // Late event with an earlier timestamp is inserted in chronological order.
    let late = store.record_event_with_context(
        9,
        1_050,
        DiagnosticEventCategory::Breakpoint,
        "late",
        "d",
        None,
        None,
        Some(7),
        None,
    );
    assert_eq!(late.relative_ms, 50);
    let result = store.query(9, None, None, None);
    assert_eq!(result.events[0].id, late.id);
    assert_eq!(
        result
            .events
            .iter()
            .filter(|event| matches!(
                event.category,
                DiagnosticEventCategory::HotReload
                    | DiagnosticEventCategory::MemorySnapshot
                    | DiagnosticEventCategory::GarbageCollection
                    | DiagnosticEventCategory::Lifecycle
            ))
            .count(),
        4
    );
}

#[test]
fn ipc_framing_payloads_and_response_parsing() {
    assert_eq!(EVENTPIPE_COMMAND_SET, 0x02);
    assert_eq!(EVENTPIPE_STOP_TRACING, 0x01);
    assert_eq!(EVENTPIPE_COLLECT_TRACING2, 0x03);
    assert_eq!(NETTRACE_FORMAT, 1);

    let header = build_ipc_header(EVENTPIPE_COMMAND_SET, EVENTPIPE_STOP_TRACING, 8).unwrap();
    assert_eq!(&header[..14], b"DOTNET_IPC_V1\0");
    assert_eq!(u16::from_le_bytes([header[14], header[15]]), 28);
    assert_eq!(header[16], 0x02);
    assert_eq!(header[17], 0x01);
    assert_eq!([header[18], header[19]], [0, 0]);
    assert!(build_ipc_header(0x02, 0x01, u16::MAX as usize).is_err());

    assert_eq!(
        build_stop_tracing_payload(0x0102_0304_0506_0708),
        0x0102_0304_0506_0708u64.to_le_bytes()
    );

    let providers = vec![
        EventPipeProviderConfig::new("System.Runtime", u64::MAX, 5, "EventCounterIntervalSec=1"),
        EventPipeProviderConfig::new("Microsoft-Windows-DotNETRuntime", 0x1980001, 5, ""),
    ];
    let payload = build_collect_tracing2_payload(64, NETTRACE_FORMAT, true, &providers);
    assert_eq!(&payload[0..4], &64u32.to_le_bytes());
    assert_eq!(&payload[4..8], &1u32.to_le_bytes());
    assert_eq!(payload[8], 1);
    assert_eq!(&payload[9..13], &2u32.to_le_bytes());
    // First provider keywords + level.
    assert_eq!(&payload[13..21], &u64::MAX.to_le_bytes());
    assert_eq!(&payload[21..25], &5u32.to_le_bytes());
    // "System.Runtime" is length-prefixed UTF-16LE including NUL terminator.
    let name_units = 14u32 + 1;
    assert_eq!(&payload[25..29], &name_units.to_le_bytes());
    assert_eq!(&payload[29..31], &("S".encode_utf16().next().unwrap()).to_le_bytes());
    let filter = "EventCounterIntervalSec=1";
    let expected_units = filter.encode_utf16().count() as u32 + 1;
    let filter_len_offset = 29 + name_units as usize * 2;
    assert_eq!(
        &payload[filter_len_offset..filter_len_offset + 4],
        &expected_units.to_le_bytes()
    );
    let filter_len = u32::from_le_bytes(
        payload[filter_len_offset..filter_len_offset + 4]
            .try_into()
            .unwrap(),
    ) as usize;
    assert_eq!(
        &payload[filter_len_offset + 4 + filter_len * 2 - 2..filter_len_offset + 4 + filter_len * 2],
        &0u16.to_le_bytes()
    );

    // OK response.
    let mut ok = Vec::new();
    ok.extend_from_slice(&build_ipc_header(0xFF, 0x00, 8).unwrap());
    ok.extend_from_slice(&1234u64.to_le_bytes());
    let parsed = read_ipc_response(&mut ok.as_slice()).unwrap();
    assert!(parsed.is_ok());
    assert_eq!(parsed.payload, 1234u64.to_le_bytes());

    // Error response with HRESULT.
    let mut err = Vec::new();
    err.extend_from_slice(&build_ipc_header(0xFF, 0xFF, 4).unwrap());
    err.extend_from_slice(&0x80131384u32.to_le_bytes());
    let parsed = read_ipc_response(&mut err.as_slice()).unwrap();
    assert!(!parsed.is_ok());
    assert_eq!(parsed.error_hresult(), Some(0x80131384));
    assert_eq!(
        parsed,
        IpcResponse {
            command_set: 0xFF,
            command_id: 0xFF,
            payload: 0x80131384u32.to_le_bytes().to_vec(),
        }
    );

    let mut bad = vec![0u8; 20];
    bad[..14].copy_from_slice(b"NOT_DOTNET_IPC");
    assert!(read_ipc_response(&mut bad.as_slice()).is_err());

    // Socket discovery helper scans candidate directories.
    let temp = TempDir::new("sockets");
    let socket_file = temp.path().join("dotnet-diagnostic-4321-999-socket");
    let _listener = UnixListener::bind(&socket_file).unwrap();
    fs::write(temp.path().join("dotnet-diagnostic-4321-000-socket"), b"").unwrap();
    assert_eq!(
        find_diagnostic_socket_in(4321, &[temp.path().join("missing"), temp.path().to_path_buf()]),
        Some(socket_file)
    );
    assert_eq!(find_diagnostic_socket_in(9999, &[temp.path().to_path_buf()]), None);
}

#[test]
fn eventpipe_start_for_pid_skips_stale_socket_and_stops_live_path() {
    let temp = TempDir::new("pid-eventpipe");
    let mut child = Command::new("sleep").arg("30").spawn().unwrap();
    let pid = child.id();
    let stale_path = temp.path().join(format!("dotnet-diagnostic-{pid}-0000000000-socket"));
    leave_stale_socket(&stale_path);
    let live_path = temp.path().join(format!("dotnet-diagnostic-{pid}-1111111111-socket"));
    let listener = UnixListener::bind(&live_path).unwrap();
    let server = thread::spawn(move || {
        let (probe, _) = listener.accept().unwrap();
        drop(probe);
        let (mut stream, _) = listener.accept().unwrap();
        let request = read_ipc_response(&mut stream).unwrap();
        assert_eq!(
            (request.command_set, request.command_id),
            (EVENTPIPE_COMMAND_SET, EVENTPIPE_COLLECT_TRACING2)
        );
        let mut reply = build_ipc_header(0xff, 0, 8).unwrap().to_vec();
        reply.extend_from_slice(&4242u64.to_le_bytes());
        stream.write_all(&reply).unwrap();
        let (mut stop_stream, _) = listener.accept().unwrap();
        let stop = read_ipc_response(&mut stop_stream).unwrap();
        assert_eq!(
            (stop.command_set, stop.command_id),
            (EVENTPIPE_COMMAND_SET, EVENTPIPE_STOP_TRACING)
        );
        assert_eq!(stop.payload, 4242u64.to_le_bytes());
    });
    let providers = vec![EventPipeProviderConfig::new(
        "Microsoft-DotNETCore-SampleProfiler",
        0,
        4,
        "",
    )];
    let (stream, session_id, path) = connect_and_start_eventpipe_for_pid_in(
        pid,
        &[temp.path().to_path_buf()],
        &providers,
        64,
        true,
        Duration::from_secs(2),
    )
    .unwrap();
    assert_eq!(session_id, 4242);
    assert_eq!(path, live_path);
    drop(stream);
    send_stop_tracing(&path, session_id).unwrap();
    server.join().unwrap();
    let _ = child.kill();
    let _ = child.wait();
}

#[test]
fn eventpipe_start_for_pid_reports_error_when_only_stale_socket_exists() {
    let temp = TempDir::new("pid-stale-only");
    let mut child = Command::new("sleep").arg("30").spawn().unwrap();
    let pid = child.id();
    let stale_path = temp.path().join(format!("dotnet-diagnostic-{pid}-0000000000-socket"));
    leave_stale_socket(&stale_path);
    let providers = vec![EventPipeProviderConfig::new(
        "Microsoft-DotNETCore-SampleProfiler",
        0,
        4,
        "",
    )];
    let error = connect_and_start_eventpipe_for_pid_in(
        pid,
        &[temp.path().to_path_buf()],
        &providers,
        64,
        false,
        Duration::from_secs(2),
    )
    .unwrap_err();
    assert!(error.contains(&pid.to_string()), "{error}");
    assert!(error.to_lowercase().contains("refused"), "{error}");
    let _ = child.kill();
    let _ = child.wait();
}

fn write_varuint(out: &mut Vec<u8>, mut value: u64) {
    loop {
        let mut byte = (value & 0x7f) as u8;
        value >>= 7;
        if value != 0 {
            byte |= 0x80;
        }
        out.push(byte);
        if value == 0 {
            break;
        }
    }
}

fn write_utf16z(out: &mut Vec<u8>, value: &str) {
    for unit in value.encode_utf16() {
        out.extend_from_slice(&unit.to_le_bytes());
    }
    out.extend_from_slice(&0u16.to_le_bytes());
}

fn write_object_header(out: &mut Vec<u8>, version: i32, type_name: &str) {
    out.push(5); // BeginPrivateObject
    out.push(5); // type object
    out.push(1); // NullReference type
    out.extend_from_slice(&version.to_le_bytes());
    out.extend_from_slice(&4i32.to_le_bytes());
    out.extend_from_slice(&(type_name.len() as i32).to_le_bytes());
    out.extend_from_slice(type_name.as_bytes());
    out.push(6); // end type object
}

fn write_block_object(out: &mut Vec<u8>, version: i32, type_name: &str, payload: &[u8]) {
    write_object_header(out, version, type_name);
    out.extend_from_slice(&(payload.len() as i32).to_le_bytes());
    let pad = (4 - (out.len() & 3)) & 3;
    out.extend(std::iter::repeat_n(0u8, pad));
    out.extend_from_slice(payload);
    out.push(6);
}

fn write_trace_object(out: &mut Vec<u8>) {
    write_trace_object_with_time(out, [0i16; 8]);
}

fn write_trace_object_with_time(out: &mut Vec<u8>, time_fields: [i16; 8]) {
    write_object_header(out, 4, "Trace");
    for field in time_fields {
        out.extend_from_slice(&field.to_le_bytes());
    }
    out.extend_from_slice(&1_000_000_000i64.to_le_bytes()); // sync QPC
    out.extend_from_slice(&1_000_000_000i64.to_le_bytes()); // 1e9 ticks/sec
    out.extend_from_slice(&8i32.to_le_bytes());
    out.extend_from_slice(&4242i32.to_le_bytes());
    out.extend_from_slice(&4i32.to_le_bytes());
    out.extend_from_slice(&1_000_000i32.to_le_bytes());
    out.push(6);
}

fn write_compressed_event(
    out: &mut Vec<u8>,
    state_timestamp: &mut u64,
    metadata_id: u32,
    thread_id: u64,
    stack_id: u32,
    timestamp_ticks: u64,
    payload: &[u8],
) {
    let delta = timestamp_ticks.saturating_sub(*state_timestamp);
    *state_timestamp = timestamp_ticks;
    if metadata_id == 0 {
        out.push(0x80);
        write_varuint(out, 0);
        write_varuint(out, payload.len() as u64);
    } else {
        out.push(0x01 | 0x04 | 0x08 | 0x80);
        write_varuint(out, metadata_id as u64);
        write_varuint(out, thread_id);
        write_varuint(out, stack_id as u64);
        write_varuint(out, delta);
        write_varuint(out, payload.len() as u64);
    }
    out.extend_from_slice(payload);
}

fn metadata_payload(
    id: u32,
    provider: &str,
    event_id: i32,
    name: &str,
    keywords: u64,
    version: i32,
    level: i32,
) -> Vec<u8> {
    let mut payload = Vec::new();
    payload.extend_from_slice(&(id as i32).to_le_bytes());
    write_utf16z(&mut payload, provider);
    payload.extend_from_slice(&event_id.to_le_bytes());
    write_utf16z(&mut payload, name);
    payload.extend_from_slice(&(keywords as i64).to_le_bytes());
    payload.extend_from_slice(&version.to_le_bytes());
    payload.extend_from_slice(&level.to_le_bytes());
    payload.extend_from_slice(&0i32.to_le_bytes()); // no V1 fields
    payload
}

fn event_counters_mean_payload(name: &str, display: &str, value: f64, interval: f32) -> Vec<u8> {
    let mut payload = Vec::new();
    write_utf16z(&mut payload, name);
    write_utf16z(&mut payload, display);
    payload.extend_from_slice(&value.to_le_bytes());
    payload.extend_from_slice(&0.0f64.to_le_bytes()); // stddev
    payload.extend_from_slice(&1i32.to_le_bytes()); // count
    payload.extend_from_slice(&value.to_le_bytes()); // min
    payload.extend_from_slice(&value.to_le_bytes()); // max
    payload.extend_from_slice(&interval.to_le_bytes());
    write_utf16z(&mut payload, "Interval=1000");
    write_utf16z(&mut payload, "Mean");
    write_utf16z(&mut payload, "");
    write_utf16z(&mut payload, "%");
    payload
}

fn event_counters_increment_payload(
    name: &str,
    display: &str,
    value: f64,
    interval: f32,
) -> Vec<u8> {
    let mut payload = Vec::new();
    write_utf16z(&mut payload, name);
    write_utf16z(&mut payload, display);
    write_utf16z(&mut payload, "00:00:01");
    payload.extend_from_slice(&value.to_le_bytes());
    payload.extend_from_slice(&interval.to_le_bytes());
    write_utf16z(&mut payload, "");
    write_utf16z(&mut payload, "Interval=1000");
    write_utf16z(&mut payload, "Sum");
    write_utf16z(&mut payload, "B");
    payload
}

#[test]
fn event_counter_layouts_do_not_depend_on_dynamic_event_ids() {
    let parsed = parse_nettrace(&build_synthetic_nettrace()).unwrap();
    let mut metadata = parsed.metadata[&1].clone();
    for id in [155, 156, 701, 702] {
        metadata.event_id = id;
        for payload in [
            event_counters_mean_payload("gc-heap-size", "GC Heap Size", 16.25, 1.0),
            event_counters_increment_payload("alloc-rate", "Allocation Rate", 16.25, 1.0),
        ] {
            let counter = decode_event_counter_payload(&metadata, &payload).unwrap();
            assert_eq!(counter.value, 16.25);
            assert_eq!(counter.interval_sec, 1.0);
            for length in 0..payload.len() {
                assert!(decode_event_counter_payload(&metadata, &payload[..length]).is_none());
            }
            let mut invalid = payload;
            invalid.extend_from_slice(&[0, 0]);
            assert!(decode_event_counter_payload(&metadata, &invalid).is_none());
        }
    }
    metadata.provider = "Other.Runtime".into();
    assert!(decode_event_counter_payload(
        &metadata,
        &event_counters_mean_payload("gc-heap-size", "GC Heap Size", 16.25, 1.0),
    ).is_none());
}

fn build_synthetic_nettrace() -> Vec<u8> {
    let mut out = Vec::new();
    out.extend_from_slice(b"Nettrace");
    let fast_header = b"!FastSerialization.1";
    out.extend_from_slice(&(fast_header.len() as i32).to_le_bytes());
    out.extend_from_slice(fast_header);
    write_trace_object(&mut out);

    // MetadataBlock with four metadata definitions.
    let mut metadata_block = Vec::new();
    metadata_block.extend_from_slice(&20u16.to_le_bytes()); // header size
    metadata_block.extend_from_slice(&1u16.to_le_bytes()); // compressed
    metadata_block.extend_from_slice(&[0u8; 16]);
    let mut metadata_ts = 0u64;
    for payload in [
        metadata_payload(1, "System.Runtime", 701, "EventCounters", 0, 0, 0),
        metadata_payload(2, "System.Runtime", 702, "EventCounters", 0, 0, 0),
        metadata_payload(3, "Microsoft-Windows-DotNETRuntime", 1, "", 1, 2, 5),
        metadata_payload(4, "Microsoft-Windows-DotNETRuntime", 2, "", 1, 2, 5),
    ] {
        write_compressed_event(
            &mut metadata_block,
            &mut metadata_ts,
            0,
            0,
            0,
            0,
            &payload,
        );
    }
    write_block_object(&mut out, 2, "MetadataBlock", &metadata_block);

    // StackBlock with one stack of two IPs (leaf first).
    let mut stack_payload = Vec::new();
    stack_payload.extend_from_slice(&1i32.to_le_bytes());
    stack_payload.extend_from_slice(&1i32.to_le_bytes());
    stack_payload.extend_from_slice(&16i32.to_le_bytes());
    stack_payload.extend_from_slice(&0x1111u64.to_le_bytes());
    stack_payload.extend_from_slice(&0x2222u64.to_le_bytes());
    write_block_object(&mut out, 2, "StackBlock", &stack_payload);

    // EventBlock with counter and GC events.
    let mut event_block = Vec::new();
    event_block.extend_from_slice(&20u16.to_le_bytes());
    event_block.extend_from_slice(&1u16.to_le_bytes());
    event_block.extend_from_slice(&[0u8; 16]);
    let mut event_ts = 0u64;
    let sync = 1_000_000_000u64;
    let ms = 1_000_000u64;
    let counters: Vec<(u32, Vec<u8>, u64)> = vec![
        (
            1,
            event_counters_mean_payload("working-set", "Working Set", 42.5, 1.0),
            sync + 100 * ms,
        ),
        (
            1,
            event_counters_mean_payload("gc-heap-size", "GC Heap Size", 1.25, 1.0),
            sync + 101 * ms,
        ),
        (
            2,
            event_counters_increment_payload("alloc-rate", "Allocation Rate", 65536.0, 1.0),
            sync + 102 * ms,
        ),
        (
            3,
            {
                let mut p = Vec::new();
                p.extend_from_slice(&7u32.to_le_bytes()); // count
                p.extend_from_slice(&2u32.to_le_bytes()); // generation (depth)
                p.extend_from_slice(&1u32.to_le_bytes()); // reason
                p.extend_from_slice(&0u32.to_le_bytes()); // type
                p.extend_from_slice(&0u16.to_le_bytes()); // clr instance
                p.extend_from_slice(&0i64.to_le_bytes());
                p
            },
            sync + 103 * ms,
        ),
        (
            4,
            {
                let mut p = Vec::new();
                p.extend_from_slice(&7u32.to_le_bytes());
                p.extend_from_slice(&2u32.to_le_bytes());
                p.extend_from_slice(&0u16.to_le_bytes());
                p
            },
            sync + 104 * ms,
        ),
    ];
    for (metadata_id, payload, timestamp) in counters {
        write_compressed_event(
            &mut event_block,
            &mut event_ts,
            metadata_id,
            77,
            1,
            timestamp,
            &payload,
        );
    }
    write_block_object(&mut out, 2, "EventBlock", &event_block);

    // SPBlock is parsed and ignored.
    let mut sp_block = Vec::new();
    sp_block.extend_from_slice(&0i64.to_le_bytes());
    sp_block.extend_from_slice(&0i32.to_le_bytes());
    write_block_object(&mut out, 2, "SPBlock", &sp_block);

    out.push(1); // NullReference end of trace
    out
}

fn first_thread_id(pid: u32) -> u64 {
    let mut ids = [0u64; 8];
    // SAFETY: the kernel writes at most the size of `ids` into it.
    let written = unsafe {
        libc::proc_pidinfo(
            pid as i32,
            28, // PROC_PIDLISTTHREADIDS, absent from `libc`.
            0,
            ids.as_mut_ptr().cast(),
            std::mem::size_of_val(&ids) as libc::c_int,
        )
    };
    assert!(written > 0, "no thread ids for {pid}");
    ids[0]
}

struct TelemetrySocketFixture {
    child: Child,
    path: PathBuf,
    listener: Option<UnixListener>,
    extra_paths: Vec<PathBuf>,
}

impl TelemetrySocketFixture {
    fn new() -> Self {
        Self::running(Command::new("sleep").arg("30"))
    }

    fn running(command: &mut Command) -> Self {
        let child = command.spawn().unwrap();
        let path =
            std::env::temp_dir().join(format!("dotnet-diagnostic-{}-m19-socket", child.id()));
        Self {
            child,
            path,
            listener: None,
            extra_paths: Vec::new(),
        }
    }

    fn publish(&mut self) {
        let listener = UnixListener::bind(&self.path).unwrap();
        listener.set_nonblocking(true).unwrap();
        self.listener = Some(listener);
    }

    fn accept(&self, command: u8) -> (UnixStream, Vec<u8>) {
        let deadline = Instant::now() + Duration::from_secs(5);
        loop {
            match self.listener.as_ref().unwrap().accept() {
                Ok((mut stream, _)) => {
                    stream.set_nonblocking(false).unwrap();
                    if let Err(error) = stream.set_read_timeout(Some(Duration::from_secs(2))) {
                        // Darwin rejects timeout options after the StopTracing peer has closed.
                        assert!(
                            command == EVENTPIPE_STOP_TRACING
                                && error.kind() == std::io::ErrorKind::InvalidInput
                        );
                    }
                    let request = read_ipc_response(&mut stream).unwrap();
                    assert_eq!(
                        (request.command_set, request.command_id),
                        (EVENTPIPE_COMMAND_SET, command)
                    );
                    return (stream, request.payload);
                }
                Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                    assert!(
                        Instant::now() < deadline,
                        "timed out accepting command {command}"
                    );
                    thread::sleep(Duration::from_millis(5));
                }
                Err(error) => panic!("accept: {error}"),
            }
        }
    }

    /// Accepts the connect-only liveness check made before a handshake.
    fn accept_probe(&self) {
        let deadline = Instant::now() + Duration::from_secs(5);
        while let Err(error) = self.listener.as_ref().unwrap().accept() {
            assert_eq!(error.kind(), std::io::ErrorKind::WouldBlock);
            assert!(Instant::now() < deadline, "timed out accepting probe");
            thread::sleep(Duration::from_millis(5));
        }
    }

    fn attach(&self, id: u64) -> UnixStream {
        let (mut stream, _) = self.accept(EVENTPIPE_COLLECT_TRACING2);
        let mut reply = build_ipc_header(0xff, 0, 8).unwrap().to_vec();
        reply.extend_from_slice(&id.to_le_bytes());
        // Exercise a fragmented IPC reply without consuming NetTrace bytes.
        stream.write_all(&reply[..7]).unwrap();
        thread::sleep(Duration::from_millis(15));
        stream.write_all(&reply[7..]).unwrap();
        stream
    }

    fn trace_bytes(&self) -> Vec<u8> {
        let mut trace = build_synthetic_nettrace();
        let offset = trace
            .windows(4)
            .position(|bytes| bytes == 4242i32.to_le_bytes())
            .unwrap();
        trace[offset..offset + 4].copy_from_slice(&self.child.id().to_le_bytes());
        trace.pop(); // Leave the live stream open for later event blocks.
        trace
    }

    fn write_gc(&self, stream: &mut UnixStream, generation: u32) {
        let mut trace = self.trace_bytes();
        let offset = trace.len();
        let mut block = Vec::new();
        block.extend_from_slice(&20u16.to_le_bytes());
        block.extend_from_slice(&1u16.to_le_bytes());
        block.extend_from_slice(&[0; 16]);
        let mut payload = 8u32.to_le_bytes().to_vec();
        payload.extend_from_slice(&generation.to_le_bytes());
        write_compressed_event(&mut block, &mut 0, 3, 77, 1, 2_000_000_000, &payload);
        write_block_object(&mut trace, 2, "EventBlock", &block);
        stream.write_all(&trace[offset..]).unwrap();
    }

    fn assert_stop(&self, id: u64) {
        let (_, payload) = self.accept(EVENTPIPE_STOP_TRACING);
        assert_eq!(payload, id.to_le_bytes());
    }

    fn assert_no_connection(&self) {
        assert_eq!(
            self.listener.as_ref().unwrap().accept().unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock
        );
    }
}

impl Drop for TelemetrySocketFixture {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
        let _ = fs::remove_file(&self.path);
        for path in &self.extra_paths {
            let _ = fs::remove_file(path);
        }
    }
}

fn wait_for_telemetry(
    collector: &TelemetryCollector,
    session: u64,
    predicate: impl Fn(&[DiagnosticTelemetrySample]) -> bool,
) -> Vec<DiagnosticTelemetrySample> {
    // Only a failing test waits this long. A live runtime on a loaded machine
    // can take more than 5 s to report.
    let deadline = Instant::now() + Duration::from_secs(30);
    loop {
        let samples = collector.samples_in_range(session, 0, u64::MAX);
        if predicate(&samples) {
            return samples;
        }
        assert!(Instant::now() < deadline, "telemetry timeout: {samples:?}");
        thread::sleep(Duration::from_millis(5));
    }
}

fn telemetry_events(session: u64) -> (mpsc::Receiver<DiagnosticTelemetrySample>, u64) {
    let (sender, receiver) = mpsc::channel();
    let subscription = mink_runtime::events::subscribe(move |event| {
        if let mink_runtime::events::Event::DebugTelemetrySampled(sample) = event
            && sample.session_id == session
        {
            let _ = sender.send(sample.clone());
        }
    });
    (receiver, subscription)
}

fn wait_for_collector_exit(collector: &TelemetryCollector, session: u64) {
    let deadline = Instant::now() + Duration::from_secs(5);
    while collector.is_collecting(session) {
        assert!(Instant::now() < deadline, "collector did not stop");
        thread::sleep(Duration::from_millis(5));
    }
}

#[test]
fn telemetry_exit_during_discovery_backoff_records_and_dispatches_one_gap_before_first_tick() {
    let mut fixture = TelemetrySocketFixture::new();
    fixture.publish();
    let (events, subscription) = telemetry_events(8901);
    let collector = TelemetryCollector::with_interval(Duration::from_secs(60), 100);
    collector.start_collector(8901, fixture.child.id()).unwrap();
    let (mut stream, _) = fixture.accept(EVENTPIPE_COLLECT_TRACING2);
    stream
        .write_all(&build_ipc_header(0xff, 0xff, 0).unwrap())
        .unwrap();
    // EOF confirms the rejected handshake was dropped and discovery entered backoff.
    assert_eq!(stream.read(&mut [0]).unwrap(), 0);
    fixture.child.kill().unwrap();
    fixture.child.wait().unwrap();
    let gap = events.recv_timeout(Duration::from_secs(5)).unwrap();
    wait_for_collector_exit(&collector, 8901);
    assert!(gap.is_gap);
    assert_eq!(collector.samples_in_range(8901, 0, u64::MAX), vec![gap]);
    assert!(events.try_recv().is_err());
    fixture.assert_no_connection();
    mink_runtime::events::unsubscribe(subscription);
}

#[test]
fn telemetry_exit_after_handshake_records_and_dispatches_one_gap_before_first_tick() {
    let mut fixture = TelemetrySocketFixture::new();
    fixture.publish();
    let (events, subscription) = telemetry_events(8902);
    let collector = TelemetryCollector::with_interval(Duration::from_secs(60), 100);
    collector.start_collector(8902, fixture.child.id()).unwrap();
    let (mut stream, _) = fixture.accept(EVENTPIPE_COLLECT_TRACING2);
    fixture.child.kill().unwrap();
    fixture.child.wait().unwrap();
    let mut reply = build_ipc_header(0xff, 0, 8).unwrap().to_vec();
    reply.extend_from_slice(&8902u64.to_le_bytes());
    stream.write_all(&reply).unwrap();
    let gap = events.recv_timeout(Duration::from_secs(5)).unwrap();
    wait_for_collector_exit(&collector, 8902);
    assert!(gap.is_gap);
    assert_eq!(collector.samples_in_range(8902, 0, u64::MAX), vec![gap]);
    assert!(events.try_recv().is_err());
    fixture.assert_no_connection();
    mink_runtime::events::unsubscribe(subscription);
}

#[test]
fn telemetry_trace_pid_mismatch_records_one_gap_and_cleans_trace_once() {
    let mut fixture = TelemetrySocketFixture::new();
    fixture.publish();
    let (events, subscription) = telemetry_events(8903);
    let collector = TelemetryCollector::with_interval(Duration::from_secs(60), 100);
    collector.start_collector(8903, fixture.child.id()).unwrap();
    let mut stream = fixture.attach(8903);
    let mut bytes = fixture.trace_bytes();
    let offset = bytes
        .windows(4)
        .position(|value| value == fixture.child.id().to_le_bytes())
        .unwrap();
    bytes[offset..offset + 4].copy_from_slice(&0u32.to_le_bytes());
    stream.write_all(&bytes).unwrap();
    let gap = events.recv_timeout(Duration::from_secs(5)).unwrap();
    wait_for_collector_exit(&collector, 8903);
    assert!(gap.is_gap);
    assert_eq!(collector.samples_in_range(8903, 0, u64::MAX), vec![gap]);
    assert!(events.try_recv().is_err());
    fixture.assert_stop(8903);
    fixture.assert_no_connection();
    mink_runtime::events::unsubscribe(subscription);
}

#[test]
fn telemetry_late_clr_consumes_gc_once_then_reconnects_with_fresh_parser_and_cleanup() {
    let mut fixture = TelemetrySocketFixture::new();
    let collector = TelemetryCollector::with_interval(Duration::from_millis(80), 100);
    collector.start_collector(830, fixture.child.id()).unwrap();
    let os = wait_for_telemetry(&collector, 830, |samples| samples.len() >= 2);
    assert!(
        os.iter()
            .all(|sample| sample.gc_heap_bytes == 0 && sample.gc_generation.is_none())
    );
    fixture.publish();
    let mut first = fixture.attach(71);
    first.write_all(&fixture.trace_bytes()).unwrap();
    let samples = wait_for_telemetry(&collector, 830, |samples| {
        samples
            .iter()
            .filter(|sample| sample.gc_heap_bytes > 0)
            .count()
            >= 3
    });
    let clr: Vec<_> = samples
        .iter()
        .filter(|sample| sample.gc_heap_bytes > 0)
        .collect();
    assert_eq!(
        clr.iter()
            .map(|sample| sample.gc_generation)
            .collect::<Vec<_>>(),
        vec![Some(2), None, None]
    );
    fixture.write_gc(&mut first, 1);
    wait_for_telemetry(&collector, 830, |samples| {
        samples.iter().any(|sample| sample.gc_generation == Some(1))
    });
    drop(first);
    fixture.assert_stop(71);
    let mut second = fixture.attach(72);
    second.write_all(&fixture.trace_bytes()).unwrap();
    wait_for_telemetry(&collector, 830, |samples| {
        samples
            .iter()
            .filter(|sample| sample.gc_generation == Some(2))
            .count()
            == 2
    });
    collector.stop_collector(830);
    fixture.assert_stop(72);
    collector.stop_collector(830);
    drop(collector);
    fixture.assert_no_connection();
}

#[test]
fn telemetry_skips_stale_first_socket_without_removing_any_candidates() {
    let mut fixture = TelemetrySocketFixture::new();
    let stale = fixture.path.with_file_name(format!(
        "dotnet-diagnostic-{}-0000000000-socket", fixture.child.id()
    ));
    let stale_listener = UnixListener::bind(&stale).unwrap();
    drop(stale_listener);
    fixture.extra_paths.push(stale.clone());
    let collector = TelemetryCollector::with_interval(Duration::from_millis(50), 100);
    collector.start_collector(892, fixture.child.id()).unwrap();
    wait_for_telemetry(&collector, 892, |samples| samples.len() >= 2);
    fixture.publish();
    let mut stream = fixture.attach(892);
    stream.write_all(&fixture.trace_bytes()).unwrap();
    let samples = wait_for_telemetry(&collector, 892, |samples| {
        samples.iter().any(|sample| sample.gc_heap_bytes == 1_250_000
            && sample.gc_generation == Some(2))
    });
    assert!(samples.iter().all(|sample| !sample.is_gap));
    collector.stop_collector(892);
    fixture.assert_stop(892);
    fixture.assert_no_connection();
    assert!(stale.exists(), "collector must leave stale sockets alone");
    assert!(fixture.path.exists(), "collector must leave live sockets alone");
}

#[test]
fn telemetry_advances_past_an_unresponsive_handshake_to_the_live_socket() {
    let mut fixture = TelemetrySocketFixture::new();
    let path = fixture.path.with_file_name(format!(
        "dotnet-diagnostic-{}-0000000000-socket", fixture.child.id()
    ));
    let listener = UnixListener::bind(&path).unwrap();
    listener.set_nonblocking(true).unwrap();
    fixture.extra_paths.push(path.clone());
    let collector = TelemetryCollector::with_interval(Duration::from_millis(50), 100);
    collector.start_collector(8921, fixture.child.id()).unwrap();
    let deadline = Instant::now() + Duration::from_secs(5);
    let _stalled = loop {
        match listener.accept() {
            Ok((stream, _)) => break stream,
            Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                assert!(Instant::now() < deadline);
                thread::sleep(Duration::from_millis(5));
            }
            Err(error) => panic!("accept: {error}"),
        }
    };
    fixture.publish();
    let mut stream = fixture.attach(8921);
    stream.write_all(&fixture.trace_bytes()).unwrap();
    let samples = wait_for_telemetry(&collector, 8921, |samples| {
        samples.iter().any(|sample| sample.gc_generation == Some(2))
    });
    assert!(samples.iter().filter(|sample| sample.gc_heap_bytes == 0).count() >= 10,
        "OS sampling must continue through the handshake timeout: {samples:?}");
    collector.stop_collector(8921);
    fixture.assert_stop(8921);
    fixture.assert_no_connection();
    assert!(path.exists());
    assert_eq!(listener.accept().unwrap_err().kind(), std::io::ErrorKind::WouldBlock);
}

#[test]
fn telemetry_pause_and_recording_pause_discard_gc_without_leaking_to_other_sessions() {
    for recording in [false, true] {
        let mut fixture = TelemetrySocketFixture::new();
        fixture.publish();
        let collector = TelemetryCollector::with_interval(Duration::from_millis(80), 100);
        collector.start_collector(1, fixture.child.id()).unwrap();
        let mut stream = fixture.attach(99);
        if recording {
            collector.set_recording_paused(1, true);
        } else {
            collector.set_paused(1, true);
        }
        stream.write_all(&fixture.trace_bytes()).unwrap();
        thread::sleep(Duration::from_millis(200));
        if recording {
            collector.set_recording_paused(1, false);
        } else {
            collector.set_paused(1, false);
        }
        let samples = wait_for_telemetry(&collector, 1, |samples| {
            samples.iter().filter(|sample| !sample.is_gap).count() >= 3
        });
        assert!(samples.iter().all(|sample| sample.gc_generation.is_none()));
        assert!(collector.samples_in_range(2, 0, u64::MAX).is_empty());
        fixture.write_gc(&mut stream, 1);
        wait_for_telemetry(&collector, 1, |samples| {
            samples.iter().any(|sample| sample.gc_generation == Some(1))
        });
        collector.clear_session(1);
        fixture.assert_stop(99);
        assert!(!collector.is_collecting(1));
        assert!(collector.samples_in_range(1, 0, u64::MAX).is_empty());
    }
}

#[test]
fn telemetry_stop_and_drop_cancel_backoff_and_handshake_without_waiting_for_runtime() {
    for handshake in [false, true] {
        let mut fixture = TelemetrySocketFixture::new();
        let collector = TelemetryCollector::with_interval(Duration::from_millis(40), 100);
        if handshake {
            fixture.publish();
        }
        collector.start_collector(1, fixture.child.id()).unwrap();
        let held = handshake.then(|| fixture.accept(EVENTPIPE_COLLECT_TRACING2).0);
        wait_for_telemetry(&collector, 1, |samples| samples.len() >= 3);
        if handshake {
            fixture.assert_no_connection();
        }
        let before = Instant::now();
        if handshake {
            drop(collector);
        } else {
            collector.stop_collector(1);
            assert!(collector
                .samples_in_range(1, 0, u64::MAX)
                .iter()
                .all(|sample| !sample.is_gap));
        }
        assert!(
            before.elapsed() < Duration::from_millis(500),
            "slow cancellation: {:?}",
            before.elapsed()
        );
        drop(held);
        if handshake {
            fixture.assert_no_connection();
        }
    }
}

#[test]
fn telemetry_replacing_session_cleans_old_trace_before_attaching_the_new_pid() {
    let mut old = TelemetrySocketFixture::new();
    let mut new = TelemetrySocketFixture::new();
    old.publish();
    new.publish();
    let collector = TelemetryCollector::with_interval(Duration::from_millis(80), 100);
    collector.start_collector(1, old.child.id()).unwrap();
    let _old_stream = old.attach(111);
    // Wait until the trace id is accepted, then replace the session before a GC is emitted.
    wait_for_telemetry(&collector, 1, |samples| !samples.is_empty());
    collector.start_collector(1, new.child.id()).unwrap();
    assert!(collector
        .samples_in_range(1, 0, u64::MAX)
        .iter()
        .all(|sample| !sample.is_gap));
    old.assert_stop(111);
    old.assert_no_connection();
    let mut new_stream = new.attach(112);
    new_stream.write_all(&new.trace_bytes()).unwrap();
    wait_for_telemetry(&collector, 1, |samples| {
        samples.iter().any(|sample| sample.gc_generation == Some(2))
    });
    collector.clear_session(1);
    new.assert_stop(112);
    new.assert_no_connection();
    assert!(collector.samples_in_range(1, 0, u64::MAX).is_empty());
}

#[test]
fn telemetry_cancellation_consumes_available_handshake_id_and_stops_trace_once() {
    let mut fixture = TelemetrySocketFixture::new();
    fixture.publish();
    let collector = TelemetryCollector::new();
    collector.start_collector(1, fixture.child.id()).unwrap();
    let _stream = fixture.attach(113);
    collector.stop_collector(1);
    fixture.assert_stop(113);
    assert!(collector.samples_in_range(1, 0, u64::MAX).is_empty());
    collector.stop_collector(1);
    fixture.assert_no_connection();
}

#[test]
fn nettrace_fastserialization_parser_decodes_counters_gc_and_streams_chunks() {
    let trace_bytes = build_synthetic_nettrace();

    // Parse in one shot.
    let parsed = parse_nettrace(&trace_bytes).expect("parse synthetic nettrace");
    assert_eq!(parsed.header.process_id, 4242);
    assert_eq!(parsed.header.pointer_size, 8);
    assert_eq!(parsed.header.qpc_frequency, 1_000_000_000);
    assert_eq!(parsed.metadata.len(), 4);
    assert_eq!(parsed.metadata.get(&1).unwrap().provider, "System.Runtime");
    assert_eq!(parsed.metadata.get(&1).unwrap().name, "EventCounters");
    assert_eq!(parsed.stacks.get(&1).unwrap(), &vec![0x1111, 0x2222]);
    assert_eq!(parsed.events.len(), 5);
    assert_eq!(parsed.events[0].metadata_id, 1);
    assert_eq!(parsed.events[0].thread_id, 77);
    assert_eq!(parsed.events[0].stack_id, 1);
    assert_eq!(parsed.events[0].timestamp_ticks, 1_100_000_000);

    let counters: Vec<DecodedCounterSample> = decode_event_counters(&parsed);
    assert_eq!(counters.len(), 3);
    assert_eq!(counters[0].name, "working-set");
    assert!((counters[0].value - 42.5).abs() < 1e-9);
    assert_eq!(counters[0].relative_ms, 100);
    assert_eq!(counters[1].name, "gc-heap-size");
    assert!((counters[1].value - 1.25).abs() < 1e-9);
    assert_eq!(counters[1].relative_ms, 101);
    assert_eq!(counters[2].name, "alloc-rate");
    assert!((counters[2].value - 65536.0).abs() < 1e-9);
    assert_eq!(counters[2].relative_ms, 102);

    let gc_events: Vec<DecodedGcEvent> = decode_gc_events(&parsed);
    assert_eq!(gc_events.len(), 2);
    assert_eq!(gc_events[0].kind, GcEventKind::Start);
    assert_eq!(gc_events[0].count, 7);
    assert_eq!(gc_events[0].generation, 2);
    assert_eq!(gc_events[0].relative_ms, 103);
    assert_eq!(gc_events[1].kind, GcEventKind::End);
    assert_eq!(gc_events[1].generation, 2);
    assert_eq!(gc_events[1].relative_ms, 104);

    // Incremental parser handles arbitrary chunk boundaries.
    let mut incremental = NettraceStreamParser::new();
    let mut collected = Vec::new();
    for chunk in trace_bytes.chunks(7) {
        collected.extend(incremental.push(chunk).expect("incremental push"));
    }
    assert_eq!(collected, parsed.events);
    assert!(incremental.is_complete());
    assert_eq!(incremental.metadata().len(), 4);
    assert_eq!(incremental.stacks().get(&1).unwrap().len(), 2);

    // Malformed header fails explicitly.
    assert!(parse_nettrace(b"NotNettrace").is_err());
}

#[test]
fn nettrace_header_preserves_wall_clock_start_and_handles_missing_time() {
    let mut out = Vec::new();
    out.extend_from_slice(b"Nettrace");
    let fast_header = b"!FastSerialization.1";
    out.extend_from_slice(&(fast_header.len() as i32).to_le_bytes());
    out.extend_from_slice(fast_header);
    // 2024-01-01T00:00:00.000Z (day of week is ignored by the parser).
    write_trace_object_with_time(&mut out, [2024, 1, 1, 1, 0, 0, 0, 0]);
    out.push(1);
    let parsed = parse_nettrace(&out).unwrap();
    assert_eq!(parsed.header.start_time_unix_ms, Some(1_704_067_200_000));

    let mut zero_time = Vec::new();
    zero_time.extend_from_slice(b"Nettrace");
    zero_time.extend_from_slice(&(fast_header.len() as i32).to_le_bytes());
    zero_time.extend_from_slice(fast_header);
    write_trace_object_with_time(&mut zero_time, [0; 8]);
    zero_time.push(1);
    let missing = parse_nettrace(&zero_time).unwrap();
    assert_eq!(missing.header.start_time_unix_ms, None);

    let mut invalid_time = Vec::new();
    invalid_time.extend_from_slice(b"Nettrace");
    invalid_time.extend_from_slice(&(fast_header.len() as i32).to_le_bytes());
    invalid_time.extend_from_slice(fast_header);
    write_trace_object_with_time(&mut invalid_time, [2024, 2, 1, 30, 0, 0, 0, 0]);
    invalid_time.push(1);
    let invalid = parse_nettrace(&invalid_time).unwrap();
    assert_eq!(invalid.header.start_time_unix_ms, None);
}

fn unix_now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|duration| duration.as_millis() as u64)
        .unwrap_or(0)
}

#[test]
fn telemetry_attaching_late_uses_the_shared_session_origin() {
    let fixture = TelemetrySocketFixture::new();
    let origin = unix_now_ms().saturating_sub(10_000);
    let collector = TelemetryCollector::with_interval(Duration::from_millis(50), 10);
    collector
        .start_collector_with_origin(811, fixture.child.id(), origin)
        .unwrap();
    let samples = wait_for_telemetry(&collector, 811, |samples| {
        samples.iter().any(|sample| !sample.is_gap)
    });
    let sample = samples
        .iter()
        .find(|sample| !sample.is_gap)
        .expect("telemetry sample");
    assert!(
        sample.relative_ms >= 9_000,
        "late telemetry attach should stay on the session clock: {sample:?}"
    );
    assert!(sample.relative_ms < 60_000);
    collector.stop_collector(811);

    // Long pauses advance the session timeline wall clock for later samples.
    collector.set_session_origin(812, origin);
    collector.push_sample(
        812,
        DiagnosticTelemetrySample {
            session_id: 812,
            timestamp_ms: origin + 65_000,
            relative_ms: 0,
            process_memory_bytes: 1,
            gc_heap_bytes: 1,
            cpu_percent_hundredths: 0,
            is_gap: false,
            gc_generation: None,
        },
    );
    assert_eq!(
        collector.latest_sample(812).unwrap().relative_ms,
        65_000
    );
}

#[test]
fn cpu_recording_started_late_offsets_samples_to_the_session_origin() {
    let mut fixture = TelemetrySocketFixture::running(Command::new("yes").stdout(Stdio::null()));
    fixture.publish();
    let profiler = CpuProfiler::with_capacity(16);
    let session_age_ms = 60_000;
    let pid = fixture.child.id();
    // Start blocks on the handshake (#977), so serve the socket from this thread.
    let mut stream = thread::scope(|scope| {
        let starter = scope.spawn(|| {
            profiler.start_recording_with_origin(1, pid, unix_now_ms() - session_age_ms)
        });
        fixture.accept_probe();
        let stream = fixture.attach(77);
        starter.join().unwrap().unwrap();
        stream
    });

    let mut trace = Vec::new();
    trace.extend_from_slice(b"Nettrace");
    let fast_header = b"!FastSerialization.1";
    trace.extend_from_slice(&(fast_header.len() as i32).to_le_bytes());
    trace.extend_from_slice(fast_header);
    write_trace_object(&mut trace);
    let block_header = [&20u16.to_le_bytes()[..], &1u16.to_le_bytes(), &[0; 16]].concat();
    let mut metadata_block = block_header.clone();
    let provider = "Microsoft-DotNETCore-SampleProfiler";
    let payload = metadata_payload(1, provider, 0, "ThreadSample", 0, 0, 0);
    write_compressed_event(&mut metadata_block, &mut 0, 0, 0, 0, 0, &payload);
    write_block_object(&mut trace, 2, "MetadataBlock", &metadata_block);
    // Samples 400 to 1500 ms after the trace's sync point, from a thread that is
    // using CPU: samples of idle or unknown threads are not counted (#998). Under
    // load the profiler may read the thread late or see it get no CPU for a
    // moment, so one sample alone could be dropped.
    let mut event_block = block_header;
    let thread_id = first_thread_id(pid);
    let mut ticks = 0;
    for at_ms in (400..=1_500).step_by(100) {
        let sampled = 1_000_000_000 + at_ms * 1_000_000;
        write_compressed_event(&mut event_block, &mut ticks, 1, thread_id, 0, sampled, &[]);
    }
    write_block_object(&mut trace, 2, "EventBlock", &event_block);
    trace.push(1);
    // The profiler needs readings of the thread around the sample to weigh it.
    thread::sleep(Duration::from_millis(1_700));
    stream.write_all(&trace).unwrap();
    drop(stream);
    fixture.assert_stop(77);

    let samples_in = |start, end| {
        profiler
            .build_snapshot(1, start, end, false, true, &|_, _| None)
            .total_samples
    };
    let deadline = Instant::now() + Duration::from_secs(5);
    while samples_in(0, u64::MAX) == 0 {
        assert!(Instant::now() < deadline, "no CPU sample arrived");
        thread::sleep(Duration::from_millis(5));
    }
    profiler.stop_recording(1);
    // Without the recording offset the samples would sit before 1.5 s.
    assert_eq!(samples_in(0, session_age_ms - 1), 0);
    assert!(samples_in(session_age_ms, u64::MAX) >= 1);
}

#[test]
fn telemetry_collector_ring_bounds_ranges_pause_gaps_and_sessions() {
    let collector = TelemetryCollector::with_interval(Duration::from_millis(50), 4);
    assert_eq!(collector.max_samples(), 4);
    for index in 0..6u64 {
        collector.push_sample(
            1,
            DiagnosticTelemetrySample {
                session_id: 1,
                timestamp_ms: 10_000 + index * 10,
                relative_ms: index * 10,
                process_memory_bytes: 1_000 + index,
                gc_heap_bytes: 500 + index,
                cpu_percent_hundredths: 100 + index as u32,
                is_gap: false,
                gc_generation: Some(0),
            },
        );
    }
    // Bounded ring keeps the newest four samples.
    let all = collector.samples_in_range(1, 0, u64::MAX);
    assert_eq!(all.len(), 4);
    assert_eq!(
        all.iter().map(|sample| sample.relative_ms).collect::<Vec<_>>(),
        vec![20, 30, 40, 50]
    );
    assert_eq!(collector.samples_in_range(1, 25, 45).len(), 2);
    assert_eq!(collector.samples_in_range(1, 50, 50).len(), 1);
    assert!(collector.samples_in_range(1, 60, 70).is_empty());
    assert!(collector.samples_in_range(1, 40, 30).is_empty());
    assert_eq!(
        collector.latest_sample(1).unwrap().relative_ms,
        50
    );

    // Strict session partition.
    collector.push_sample(
        2,
        DiagnosticTelemetrySample {
            session_id: 2,
            timestamp_ms: 20_000,
            relative_ms: 5,
            process_memory_bytes: 9,
            gc_heap_bytes: 0,
            cpu_percent_hundredths: 0,
            is_gap: false,
            gc_generation: None,
        },
    );
    assert_eq!(collector.samples_in_range(2, 0, u64::MAX).len(), 1);
    assert_eq!(collector.samples_in_range(1, 0, u64::MAX).len(), 4);

    // Pause and recording pause emit explicit gap markers instead of zeros.
    collector.set_paused(1, true);
    let gaps_after_pause = collector
        .samples_in_range(1, 0, u64::MAX)
        .into_iter()
        .filter(|sample| sample.is_gap)
        .count();
    assert_eq!(gaps_after_pause, 1);
    collector.set_paused(1, true); // unchanged -> no duplicate gap
    let still_one = collector
        .samples_in_range(1, 0, u64::MAX)
        .into_iter()
        .filter(|sample| sample.is_gap)
        .count();
    assert_eq!(still_one, 1);
    collector.set_paused(1, false);
    collector.set_recording_paused(1, true);
    collector.set_recording_paused(1, false);
    let gaps = collector
        .samples_in_range(1, 0, u64::MAX)
        .into_iter()
        .filter(|sample| sample.is_gap)
        .count();
    assert_eq!(gaps, 4);
    let gap_sample = collector
        .samples_in_range(1, 0, u64::MAX)
        .into_iter()
        .find(|sample| sample.is_gap)
        .unwrap();
    assert_eq!(gap_sample.process_memory_bytes, 0);
    assert_eq!(gap_sample.cpu_percent_hundredths, 0);

    collector.clear_session(1);
    assert!(collector.samples_in_range(1, 0, u64::MAX).is_empty());
    assert_eq!(collector.samples_in_range(2, 0, u64::MAX).len(), 1);
}

fn find_node<'a>(
    nodes: &'a [mink_runtime::debug::model::CpuProfileNode],
    name: &str,
) -> Option<&'a mink_runtime::debug::model::CpuProfileNode> {
    for node in nodes {
        if node.function_name == name {
            return Some(node);
        }
        if let Some(found) = find_node(&node.children, name) {
            return Some(found);
        }
    }
    None
}

#[test]
fn cpu_profiler_call_tree_self_inclusive_range_external_and_unresolved() {
    let profiler = CpuProfiler::with_capacity(100);
    assert!(!profiler.is_recording(1));
    assert!(profiler.start_recording(1, 0).is_err());
    profiler.stop_recording(999); // no-op

    let work = || RawProfileFrame::resolved("MyApp.Work", "MyApp");
    let main = || RawProfileFrame::resolved("MyApp.Main", "MyApp");
    let helper = || RawProfileFrame::resolved("MyApp.Helper", "MyApp");
    let select = || RawProfileFrame::resolved("System.Linq.Enumerable.Select", "System.Linq");

    // Frames are leaf-first.
    profiler.record_sample(
        1,
        RawCpuSample::new(10, 10.0, vec![work(), main()]),
    );
    profiler.record_sample(
        1,
        RawCpuSample::new(20, 30.0, vec![work(), main()]),
    );
    profiler.record_sample(
        1,
        RawCpuSample::new(50, 20.0, vec![select(), main()]),
    );
    profiler.record_sample(
        1,
        RawCpuSample::new(80, 40.0, vec![helper(), main()]),
    );
    profiler.record_sample(
        1,
        RawCpuSample::new(200, 100.0, vec![helper(), main()]),
    );

    let no_resolver = |_: &str, _: &str| None;
    let resolver = |_: &str, function: &str| -> Option<(Option<String>, Option<u32>)> {
        if function == "MyApp.Work" {
            Some((Some("/workspace/Work.cs".to_string()), Some(42)))
        } else {
            None
        }
    };

    let snapshot = profiler.build_snapshot(1, 0, 100, false, true, &resolver);
    assert_eq!(snapshot.session_id, 1);
    assert_eq!(snapshot.range_start_ms, 0);
    assert_eq!(snapshot.range_end_ms, 100);
    assert_eq!(snapshot.total_samples, 4);
    assert_eq!(snapshot.session_sample_count, 5);
    let outside = profiler.build_snapshot(1, 500, 600, false, true, &no_resolver);
    assert_eq!((outside.total_samples, outside.session_sample_count), (0, 5));

    let main_node = find_node(&snapshot.call_tree, "MyApp.Main").expect("Main node");
    assert!((main_node.total_cpu_ms - 100.0).abs() < 1e-9);
    assert!((main_node.total_cpu_percent - 100.0).abs() < 1e-9);
    assert!((main_node.self_cpu_ms - 0.0).abs() < 1e-9);

    let work_node = find_node(&snapshot.call_tree, "MyApp.Work").expect("Work node");
    assert!((work_node.self_cpu_ms - 40.0).abs() < 1e-9);
    assert!((work_node.total_cpu_ms - 40.0).abs() < 1e-9);
    assert!((work_node.self_cpu_percent - 40.0).abs() < 1e-9);
    assert_eq!(work_node.source_file.as_deref(), Some("/workspace/Work.cs"));
    assert_eq!(work_node.source_line, Some(42));
    assert!(!work_node.is_external_code);

    let select_node = find_node(&snapshot.call_tree, "System.Linq.Enumerable.Select")
        .expect("external node shown");
    assert!(select_node.is_external_code);
    assert!((select_node.self_cpu_ms - 20.0).abs() < 1e-9);
    // Out-of-range sample at 200ms is excluded.
    let helper_node = find_node(&snapshot.call_tree, "MyApp.Helper").expect("Helper node");
    assert!((helper_node.self_cpu_ms - 40.0).abs() < 1e-9);

    assert!(!snapshot.hot_paths.is_empty());
    assert!(snapshot.hot_paths.windows(2).all(|pair| {
        pair[0].self_cpu_ms >= pair[1].self_cpu_ms
            && (pair[0].self_cpu_ms > pair[1].self_cpu_ms
                || pair[0].total_cpu_ms >= pair[1].total_cpu_ms)
    }));
    let hot_work = snapshot
        .hot_paths
        .iter()
        .find(|node| node.function_name == "MyApp.Work")
        .expect("Work hot path");
    assert!((hot_work.self_cpu_ms - 40.0).abs() < 1e-9);
    let hot_select = snapshot
        .hot_paths
        .iter()
        .find(|node| node.function_name == "System.Linq.Enumerable.Select")
        .expect("Select hot path");
    assert!(hot_select.is_external_code);

    // Time-range recalculation: only the first two samples fall in [0, 35].
    let ranged = profiler.build_snapshot(1, 0, 35, false, true, &no_resolver);
    assert_eq!(ranged.total_samples, 2);
    let ranged_work = find_node(&ranged.call_tree, "MyApp.Work").expect("ranged Work");
    assert!((ranged_work.self_cpu_ms - 40.0).abs() < 1e-9);
    assert!((ranged_work.self_cpu_percent - 100.0).abs() < 1e-9);
    assert!((ranged_work.total_cpu_percent - 100.0).abs() < 1e-9);
    assert!(find_node(&ranged.call_tree, "System.Linq.Enumerable.Select").is_none());
    assert!(find_node(&ranged.call_tree, "MyApp.Helper").is_none());

    // Hiding external code collapses Sample 3's external leaf into its user
    // parent while preserving inclusive CPU totals.
    let collapsed = profiler.build_snapshot(1, 0, 100, false, false, &no_resolver);
    assert!(find_node(&collapsed.call_tree, "System.Linq.Enumerable.Select").is_none());
    let collapsed_main = find_node(&collapsed.call_tree, "MyApp.Main").expect("Main");
    assert!((collapsed_main.total_cpu_ms - 100.0).abs() < 1e-9);
    // The external leaf's 20ms self time rolls to the nearest kept frame.
    assert!((collapsed_main.self_cpu_ms - 20.0).abs() < 1e-9);
    assert!(!collapsed
        .hot_paths
        .iter()
        .any(|node| node.function_name == "System.Linq.Enumerable.Select"));

    // Just My Code hides both external and unresolved frames.
    let jmc = profiler.build_snapshot(1, 0, 100, true, true, &no_resolver);
    assert!(find_node(&jmc.call_tree, "System.Linq.Enumerable.Select").is_none());
    let jmc_main = find_node(&jmc.call_tree, "MyApp.Main").expect("Main");
    assert!((jmc_main.total_cpu_ms - 100.0).abs() < 1e-9);

    // Unresolved frame marking never fabricates a symbol.
    profiler.record_sample(
        2,
        RawCpuSample::new(
            10,
            10.0,
            vec![
                RawProfileFrame::unresolved(Some(0xdead)),
                RawProfileFrame::resolved("MyApp.Main", "MyApp"),
            ],
        ),
    );
    let unresolved_snapshot = profiler.build_snapshot(2, 0, 50, false, true, &no_resolver);
    let unresolved_node = find_node(&unresolved_snapshot.call_tree, UNRESOLVED_FRAME_LABEL)
        .expect("unresolved node present");
    assert!(unresolved_node.is_unresolved);
    assert_eq!(unresolved_node.module_name, "0xdead");
    assert!((unresolved_node.self_cpu_ms - 10.0).abs() < 1e-9);
    let unresolved_hot = unresolved_snapshot
        .hot_paths
        .iter()
        .find(|node| node.is_unresolved)
        .expect("unresolved in hot paths");
    assert_eq!(unresolved_hot.function_name, UNRESOLVED_FRAME_LABEL);
    let unresolved_jmc = profiler.build_snapshot(2, 0, 50, true, true, &no_resolver);
    assert!(find_node(&unresolved_jmc.call_tree, UNRESOLVED_FRAME_LABEL).is_none());
    let unresolved_jmc_main =
        find_node(&unresolved_jmc.call_tree, "MyApp.Main").expect("Main after collapse");
    assert!((unresolved_jmc_main.self_cpu_ms - 10.0).abs() < 1e-9);

    profiler.clear_session(1);
    let empty = profiler.build_snapshot(1, 0, 100, false, true, &no_resolver);
    assert_eq!(empty.total_samples, 0);
    assert!(empty.hot_paths.is_empty());
    assert!(empty.call_tree.is_empty());
}

#[test]
fn cpu_profiler_failed_start_keeps_recording_off_and_records_nothing() {
    let profiler = CpuProfiler::with_capacity(16);
    let mut child = Command::new("sleep").arg("30").spawn().unwrap();
    let error = profiler
        .start_recording_with_origin(1, child.id(), 0)
        .unwrap_err();
    assert!(!error.is_empty());
    assert!(!profiler.is_recording(1));
    let snapshot = profiler.build_snapshot(1, 0, u64::MAX, false, true, &|_, _| None);
    assert_eq!(snapshot.total_samples, 0);
    assert!(snapshot.hot_paths.is_empty());
    let _ = child.kill();
    let _ = child.wait();
}

#[test]
fn cpu_profiler_stop_during_start_cancels_and_sends_stop_tracing_to_live_path() {
    let mut child = Command::new("sleep").arg("30").spawn().unwrap();
    let pid = child.id();
    let socket_path = PathBuf::from("/tmp").join(format!("dotnet-diagnostic-{pid}-977-socket"));
    let _ = fs::remove_file(&socket_path);
    let listener = UnixListener::bind(&socket_path).unwrap();
    let (request_seen_tx, request_seen_rx) = mpsc::channel();
    let (release_tx, release_rx) = mpsc::channel();
    let server = thread::spawn(move || {
        let (probe, _) = listener.accept().unwrap();
        drop(probe);
        let (mut stream, _) = listener.accept().unwrap();
        let request = read_ipc_response(&mut stream).unwrap();
        assert_eq!(
            (request.command_set, request.command_id),
            (EVENTPIPE_COMMAND_SET, EVENTPIPE_COLLECT_TRACING2)
        );
        request_seen_tx.send(()).unwrap();
        release_rx.recv_timeout(Duration::from_secs(3)).unwrap();
        let mut reply = build_ipc_header(0xff, 0, 8).unwrap().to_vec();
        reply.extend_from_slice(&88u64.to_le_bytes());
        stream.write_all(&reply).unwrap();
        let (mut stop_stream, _) = listener.accept().unwrap();
        let stop = read_ipc_response(&mut stop_stream).unwrap();
        assert_eq!(
            (stop.command_set, stop.command_id),
            (EVENTPIPE_COMMAND_SET, EVENTPIPE_STOP_TRACING)
        );
        assert_eq!(stop.payload, 88u64.to_le_bytes());
    });
    let profiler = std::sync::Arc::new(CpuProfiler::with_capacity(16));
    let starter = std::sync::Arc::clone(&profiler);
    let start = thread::spawn(move || starter.start_recording_with_origin(1, pid, 0));
    request_seen_rx
        .recv_timeout(Duration::from_secs(5))
        .expect("handshake request received");
    profiler.stop_recording(1);
    assert!(!profiler.is_recording(1));
    release_tx.send(()).unwrap();
    let result = start.join().unwrap();
    assert!(result.is_err(), "cancelled start must fail: {result:?}");
    server.join().unwrap();
    assert!(!profiler.is_recording(1));
    let snapshot = profiler.build_snapshot(1, 0, u64::MAX, false, true, &|_, _| None);
    assert_eq!(snapshot.total_samples, 0);
    assert!(snapshot.hot_paths.is_empty());
    let _ = fs::remove_file(&socket_path);
    let _ = child.kill();
    let _ = child.wait();
}

fn row_for<'a>(
    comparison: &'a mink_runtime::debug::model::MemorySnapshotComparison,
    type_name: &str,
) -> Option<&'a mink_runtime::debug::model::MemoryHeapTypeRow> {
    comparison
        .rows
        .iter()
        .find(|row| row.type_name == type_name)
}

#[test]
fn memory_snapshots_graph_cycles_paths_diffs_and_incompatibility() {
    let manager = MemorySnapshotManager::new();

    let root = 0x1000u64;
    let b1 = 0x2000u64;
    let b2 = 0x3000u64;
    let c1 = 0x4000u64;
    let c2 = 0x5000u64;
    let string = 0x6000u64;
    let objects1 = vec![
        HeapSnapshotObject::new(root, "MyApp.Root", 20),
        HeapSnapshotObject::new(b1, "MyApp.Node", 10),
        HeapSnapshotObject::new(b2, "MyApp.Node", 10),
        HeapSnapshotObject::new(c1, "MyApp.Cycle", 5),
        HeapSnapshotObject::new(c2, "MyApp.Cycle", 5),
        HeapSnapshotObject::new(string, "System.String", 8),
    ];
    let edges1 = vec![
        HeapSnapshotEdge::new(root, b1),
        HeapSnapshotEdge::new(root, string),
        HeapSnapshotEdge::new(b1, b2),
        HeapSnapshotEdge::new(b2, b1),
        HeapSnapshotEdge::new(c1, c2),
        HeapSnapshotEdge::new(c2, c1),
    ];
    let roots1 = vec![HeapSnapshotRoot::new(root, "Stack")];
    let snap1 = manager.record_parsed_heap_snapshot(
        1,
        4242,
        100,
        objects1.clone(),
        edges1.clone(),
        roots1.clone(),
    );
    assert_eq!(snap1.snapshot_id, 1);
    assert_eq!(snap1.status, "complete");
    assert_eq!(snap1.error_message, None);
    assert_eq!(snap1.total_objects, 6);
    assert_eq!(snap1.total_heap_bytes, 58);
    assert_eq!(snap1.objects_diff, 0);
    assert_eq!(snap1.heap_bytes_diff, 0);

    let base_comparison = manager.compare_snapshots(1, snap1.snapshot_id, None, None, false);
    assert_eq!(base_comparison.error_message, None);
    assert_eq!(base_comparison.baseline_snapshot_id, None);
    let root_row = row_for(&base_comparison, "MyApp.Root").unwrap();
    assert_eq!(root_row.count, 1);
    assert_eq!(root_row.shallow_size_bytes, 20);
    assert_eq!(root_row.inclusive_size_bytes, 48);
    assert!(!root_row.is_system_type);
    assert_eq!(
        root_row.paths_to_root,
        vec!["Root(Stack) -> MyApp.Root".to_string()]
    );

    let node_row = row_for(&base_comparison, "MyApp.Node").unwrap();
    assert_eq!(node_row.count, 2);
    assert_eq!(node_row.shallow_size_bytes, 20);
    assert_eq!(node_row.inclusive_size_bytes, 20);
    assert!(node_row.paths_to_root.len() >= 2);
    assert!(node_row.paths_to_root[0]
        .starts_with("Root(Stack) -> MyApp.Root -> MyApp.Node"));

    // Cycle-safe inclusive size bounded even though Cycle objects reference each other.
    let cycle_row = row_for(&base_comparison, "MyApp.Cycle").unwrap();
    assert_eq!(cycle_row.count, 2);
    assert_eq!(cycle_row.shallow_size_bytes, 10);
    assert_eq!(cycle_row.inclusive_size_bytes, 10);
    assert!(cycle_row.paths_to_root.is_empty());

    let string_row = row_for(&base_comparison, "System.String").unwrap();
    assert!(string_row.is_system_type);
    assert_eq!(string_row.inclusive_size_bytes, 8);
    assert_eq!(
        string_row.paths_to_root,
        vec!["Root(Stack) -> MyApp.Root -> System.String".to_string()]
    );

    // Second snapshot: grow Node count, add a new type, keep process identity.
    let b3 = 0x7000u64;
    let new_type = 0x8000u64;
    let objects2 = vec![
        HeapSnapshotObject::new(root, "MyApp.Root", 20),
        HeapSnapshotObject::new(b1, "MyApp.Node", 10),
        HeapSnapshotObject::new(b2, "MyApp.Node", 10),
        HeapSnapshotObject::new(b3, "MyApp.Node", 10),
        HeapSnapshotObject::new(c1, "MyApp.Cycle", 5),
        HeapSnapshotObject::new(c2, "MyApp.Cycle", 5),
        HeapSnapshotObject::new(string, "System.String", 8),
        HeapSnapshotObject::new(new_type, "MyApp.NewType", 16),
    ];
    let edges2 = vec![
        HeapSnapshotEdge::new(root, b1),
        HeapSnapshotEdge::new(root, string),
        HeapSnapshotEdge::new(b1, b2),
        HeapSnapshotEdge::new(b2, b1),
        HeapSnapshotEdge::new(b2, b3),
        HeapSnapshotEdge::new(c1, c2),
        HeapSnapshotEdge::new(c2, c1),
        HeapSnapshotEdge::new(new_type, string),
    ];
    let snap2 = manager.record_parsed_heap_snapshot(
        1,
        4242,
        200,
        objects2,
        edges2,
        roots1,
    );
    assert_eq!(snap2.snapshot_id, 2);
    assert_eq!(snap2.total_objects, 8);
    assert_eq!(snap2.total_heap_bytes, 84);
    assert_eq!(snap2.objects_diff, 2);
    assert_eq!(snap2.heap_bytes_diff, 26);

    let list = manager.list_snapshots(1);
    assert_eq!(list.len(), 2);
    assert_eq!(list[0].snapshot_id, 1);
    assert_eq!(list[1].snapshot_id, 2);
    assert_eq!(list[1].objects_diff, 2);
    assert_eq!(list[1].heap_bytes_diff, 26);

    let diff = manager.compare_snapshots(1, snap2.snapshot_id, Some(snap1.snapshot_id), None, false);
    assert_eq!(diff.error_message, None);
    let node_diff = row_for(&diff, "MyApp.Node").unwrap();
    assert_eq!(node_diff.count, 3);
    assert_eq!(node_diff.count_diff, 1);
    assert_eq!(node_diff.size_diff, 10);
    assert!(!node_diff.is_new_type);
    let new_row = row_for(&diff, "MyApp.NewType").unwrap();
    assert_eq!(new_row.count, 1);
    assert_eq!(new_row.count_diff, 1);
    assert_eq!(new_row.size_diff, 16);
    assert!(new_row.is_new_type);
    assert_eq!(new_row.inclusive_size_bytes, 24);
    let string_diff = row_for(&diff, "System.String").unwrap();
    assert_eq!(string_diff.count_diff, 0);
    assert_eq!(string_diff.size_diff, 0);
    assert!(!string_diff.is_new_type);

    let filtered = manager.compare_snapshots(
        1,
        snap2.snapshot_id,
        Some(snap1.snapshot_id),
        Some("node"),
        false,
    );
    assert_eq!(filtered.rows.len(), 1);
    assert_eq!(filtered.rows[0].type_name, "MyApp.Node");

    let no_system = manager.compare_snapshots(
        1,
        snap2.snapshot_id,
        Some(snap1.snapshot_id),
        None,
        true,
    );
    assert!(row_for(&no_system, "System.String").is_none());
    assert!(row_for(&no_system, "MyApp.Node").is_some());

    // Incompatible process identity is rejected rather than producing a misleading diff.
    let snap_other_process = manager.record_parsed_heap_snapshot(
        1,
        9999,
        250,
        vec![HeapSnapshotObject::new(0x9000, "MyApp.Node", 10)],
        vec![],
        vec![],
    );
    let incompatible = manager.compare_snapshots(
        1,
        snap_other_process.snapshot_id,
        Some(snap2.snapshot_id),
        None,
        false,
    );
    assert!(incompatible.rows.is_empty());
    assert!(incompatible
        .error_message
        .as_deref()
        .is_some_and(|message| message.contains("different processes")));

    // Session snapshot tables are strictly partitioned and unknown ids are rejected.
    let session2_snap = manager.record_parsed_heap_snapshot(
        2,
        4242,
        300,
        vec![HeapSnapshotObject::new(0xa000, "MyApp.Root", 1)],
        vec![],
        vec![],
    );
    assert_eq!(manager.list_snapshots(2).len(), 1);
    let session2_compare =
        manager.compare_snapshots(2, session2_snap.snapshot_id, None, None, false);
    assert_eq!(session2_compare.error_message, None);
    assert_eq!(session2_compare.rows.len(), 1);
    assert_eq!(session2_compare.rows[0].type_name, "MyApp.Root");
    let unknown_baseline = manager.compare_snapshots(
        2,
        session2_snap.snapshot_id,
        Some(999),
        None,
        false,
    );
    assert!(unknown_baseline.rows.is_empty());
    assert!(unknown_baseline.error_message.is_some());
    let unknown_current = manager.compare_snapshots(
        1,
        999,
        Some(snap1.snapshot_id),
        None,
        false,
    );
    assert!(unknown_current.rows.is_empty());
    assert!(unknown_current.error_message.is_some());

    // Failed capture is reported honestly and cannot be compared.
    let failed = manager.take_snapshot(1, 9_999_999, 400);
    assert_eq!(failed.status, "failed");
    assert!(failed.error_message.is_some());
    assert_eq!(failed.total_objects, 0);
    assert_eq!(failed.total_heap_bytes, 0);
    let from_failed = manager.compare_snapshots(1, snap2.snapshot_id, Some(failed.snapshot_id), None, false);
    assert!(from_failed.rows.is_empty());
    assert!(from_failed.error_message.is_some());
    let failed_self = manager.compare_snapshots(1, failed.snapshot_id, None, None, false);
    assert!(failed_self.rows.is_empty());
    assert!(failed_self.error_message.is_some());
    assert_eq!(manager.list_snapshots(1).len(), 4);
}

#[test]
fn memory_snapshot_capture_does_not_block_listing_and_refuses_a_second_one() {
    let manager = MemorySnapshotManager::new();
    let outer = manager.take_snapshot_with(1, 7, 10, || {
        // Both calls would deadlock if the capture held the snapshot list.
        assert!(manager.list_snapshots(1).is_empty());
        let refused = manager.take_snapshot_with(1, 7, 11, || panic!("must not capture"));
        assert_eq!(refused.snapshot_id, 0);
        assert_eq!(refused.status, "failed");
        assert!(refused.error_message.unwrap().contains("already in progress"));
        // Another session is unaffected.
        let other = manager.take_snapshot_with(2, 8, 12, || Err("no heap".to_string()));
        assert_eq!(other.snapshot_id, 1);
        Ok((
            vec![HeapSnapshotObject::new(1, "App.A", 8)],
            Vec::new(),
            Vec::new(),
        ))
    });
    assert_eq!(outer.status, "complete");
    assert_eq!(manager.list_snapshots(1).len(), 1);
    let next = manager.take_snapshot_with(1, 7, 13, || Err("no heap".to_string()));
    assert_eq!(next.snapshot_id, 2, "the capture slot is released");
}

#[test]
fn memory_snapshot_cap_keeps_the_compared_pair_and_reports_the_removed_one() {
    let manager = MemorySnapshotManager::new();
    let take = || manager.record_parsed_heap_snapshot(1, 7, 0, Vec::new(), Vec::new(), Vec::new());
    for _ in 0..10 {
        assert_eq!(take().removed_snapshot_id, None);
    }
    // Snapshot 2 against baseline 1: both outlive older unprotected ones.
    assert_eq!(manager.compare_snapshots(1, 2, Some(1), None, false).error_message, None);

    assert_eq!(take().removed_snapshot_id, Some(3));
    assert_eq!(take().removed_snapshot_id, Some(4));

    let listed = manager.list_snapshots(1);
    let ids: Vec<u64> = listed.iter().map(|summary| summary.snapshot_id).collect();
    assert_eq!(ids, [1, 2, 5, 6, 7, 8, 9, 10, 11, 12]);
    assert!(listed.iter().all(|summary| summary.removed_snapshot_id.is_none()));
}

#[test]
fn memory_snapshot_paths_are_distinct_and_traversal_is_bounded_across_types() {
    let manager = MemorySnapshotManager::new();
    const CHAIN: u64 = 100_000;
    const HEADS: u64 = 12;
    let mut objects: Vec<_> = (0..CHAIN)
        .map(|index| HeapSnapshotObject::new(1_000 + index, "App.Link", 1))
        .collect();
    let mut edges: Vec<_> = (0..CHAIN - 1)
        .map(|index| HeapSnapshotEdge::new(1_000 + index, 1_001 + index))
        .collect();
    let mut roots = Vec::new();
    // Each head type reaches the whole chain; head 0 has many twin objects.
    for head in 0..HEADS {
        objects.push(HeapSnapshotObject::new(head + 1, format!("App.Head{head:02}"), 100));
        edges.push(HeapSnapshotEdge::new(head + 1, 1_000));
        roots.push(HeapSnapshotRoot::new(head + 1, "Stack"));
    }
    for twin in 0..10 {
        let address = 500 + twin;
        objects.push(HeapSnapshotObject::new(address, "App.Twin", 1));
        roots.push(HeapSnapshotRoot::new(address, "Handle"));
    }
    let snapshot = manager.record_parsed_heap_snapshot(1, 7, 0, objects, edges, roots);
    let comparison = manager.compare_snapshots(1, snapshot.snapshot_id, None, None, false);

    let twin = row_for(&comparison, "App.Twin").unwrap();
    assert_eq!(twin.paths_to_root, vec!["Root(Handle) -> App.Twin".to_string()]);
    let partial = comparison.rows.iter().filter(|row| row.inclusive_is_partial).count();
    assert!(partial > 1, "the shared budget runs out");
    for row in &comparison.rows {
        assert!(row.inclusive_size_bytes >= row.shallow_size_bytes);
    }
}

struct DotnetFixture {
    temp: TempDir,
    app_dll: PathBuf,
    child: Option<Child>,
    stdout_rx: Option<mpsc::Receiver<String>>,
    stale_path: Option<PathBuf>,
}

impl DotnetFixture {
    fn build_and_start(label: &str) -> Self {
        Self::build_and_start_mode(label, false, "net9.0")
    }

    fn build_and_start_mode(label: &str, late: bool, framework: &str) -> Self {
        let temp = TempDir::new(label);
        fs::write(
            temp.path().join("App.csproj"),
            r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net9.0</TargetFramework>
    <Nullable>disable</Nullable>
    <ImplicitUsings>enable</ImplicitUsings>
  </PropertyGroup>
</Project>
"#.replace("net9.0", framework),
        )
        .unwrap();
        fs::write(
            temp.path().join("NuGet.config"),
            "<configuration><packageSources><clear /></packageSources></configuration>",
        )
        .unwrap();
        fs::write(
            temp.path().join("Program.cs"),
            r#"using System;
using System.Collections.Generic;
using System.Diagnostics.Tracing;
using System.IO;
using System.Threading;
[EventSource(Name = "HeapProbe")]
class ProbeSource : EventSource {
    [Event(700)] public void Reserve() { WriteEvent(700); }
}
class ProbeListener : EventListener {
    protected override void OnEventSourceCreated(EventSource source) {
        if (source.Name == "HeapProbe") EnableEvents(source, EventLevel.Verbose);
    }
}
class LeakyNode {
    public string Name;
    public LeakyNode Next;
    public LeakyNode(string name) { Name = name; }
}
class Box<T> { public T Value; public Box(T value) { Value = value; } }
class GlobalThing { }
class Program {
    static int HotPath(int x) {
        int acc = 0;
        for (int i = 0; i < 20000; i++) { acc += (x ^ i) * 3; }
        return acc;
    }
    static void Idle() { while (true) Thread.Sleep(5000); }
    static void Spin() { while (true) HotPath(1); }
    static void Main() {
        using var listener = new ProbeListener();
        using var source = new ProbeSource();
        source.Reserve();
        var retained = new List<byte[]>();
        for (int i = 0; i < 16; i++) retained.Add(new byte[1024 * 1024]);
        var keep = new List<LeakyNode>();
        for (int i = 0; i < 200; i++) {
            var node = new LeakyNode("node-" + i);
            if (i > 0) keep[i - 1].Next = node;
            keep.Add(node);
        }
        var box = new Box<int>(42);
        var globals = new GlobalThing[] { new GlobalThing() };
        var captured = 7;
        Func<int> appClosure = () => captured + 1;
        new Thread(Idle) { IsBackground = true }.Start();
        new Thread(Spin) { IsBackground = true }.Start();
        Console.WriteLine("READY");
        Console.Out.Flush();
        int x = 1;
        while (true) {
            if (File.Exists("collect")) {
                File.Delete("collect");
                GC.Collect(2, GCCollectionMode.Forced, true, true);
                Console.WriteLine("COLLECTED " + GC.GetTotalMemory(false));
                Console.Out.Flush();
            }
            for (int j = 0; j < 10; j++) x = HotPath(x + j);
            Thread.Sleep(40);
            GC.KeepAlive(retained);
            GC.KeepAlive(keep);
            GC.KeepAlive(box);
            GC.KeepAlive(globals);
            GC.KeepAlive(appClosure);
        }
    }
}
"#,
        )
        .unwrap();
        let build = Command::new("dotnet")
            .args(["build", "-c", "Release", "--nologo", "-v:q", "-p:RestoreIgnoreFailedSources=true"])
            .current_dir(temp.path())
            .env("DOTNET_CLI_TELEMETRY_OPTOUT", "1")
            .env("DOTNET_NOLOGO", "1")
            .env("DOTNET_SKIP_FIRST_TIME_EXPERIENCE", "1")
            .output()
            .expect("run dotnet build");
        assert!(
            build.status.success(),
            "dotnet build failed:\nstdout:\n{}\nstderr:\n{}",
            String::from_utf8_lossy(&build.stdout),
            String::from_utf8_lossy(&build.stderr)
        );
        let app_dll = temp.path().join(format!("bin/Release/{framework}/App.dll"));
        assert!(app_dll.is_file(), "missing built app at {}", app_dll.display());
        let mut command = if late {
            let mut command = Command::new("sh");
            command.args(["-c", "while [ ! -f start ]; do sleep 0.05; done; exec dotnet \"$1\"", "heap-probe"]);
            command
        } else {
            Command::new("dotnet")
        };
        let mut child = command.arg(&app_dll)
            .current_dir(temp.path())
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .expect("spawn dotnet app");
        let stdout = child.stdout.take().expect("piped stdout");
        let (tx, rx) = mpsc::channel();
        thread::spawn(move || {
            use std::io::BufRead;
            let reader = std::io::BufReader::new(stdout);
            for line in reader.lines().map_while(Result::ok) {
                if tx.send(line).is_err() {
                    break;
                }
            }
        });
        let mut fixture = Self {
            temp,
            app_dll,
            child: Some(child),
            stdout_rx: Some(rx),
            stale_path: None,
        };
        if !late {
            fixture.wait_ready();
        }
        fixture
    }

    fn wait_ready(&mut self) {
        let started = Instant::now();
        let mut ready = false;
        while started.elapsed() < Duration::from_secs(10) {
            if let Ok(line) = self.stdout_rx.as_ref().unwrap().try_recv() {
                if line.contains("READY") {
                    ready = true;
                    break;
                }
            }
            if !self.is_alive() {
                break;
            }
            thread::sleep(Duration::from_millis(20));
        }
        assert!(ready, ".NET probe app did not print READY");
    }

    fn pid(&self) -> u32 {
        self.child.as_ref().expect("child present").id()
    }

    fn is_alive(&mut self) -> bool {
        self.child
            .as_mut()
            .and_then(|child| child.try_wait().ok())
            .map(|status| status.is_none())
            .unwrap_or(false)
    }

    fn stop(&mut self) {
        if let Some(mut child) = self.child.take() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

impl Drop for DotnetFixture {
    fn drop(&mut self) {
        self.stop();
        if let Some(path) = &self.stale_path {
            let _ = fs::remove_file(path);
        }
        let _ = &self.temp;
        let _ = &self.app_dll;
        let _ = self.stdout_rx.take();
    }
}

fn wait_for_socket(pid: u32, timeout: Duration) -> PathBuf {
    let started = Instant::now();
    while started.elapsed() < timeout {
        if let Some(path) = find_diagnostic_socket(pid) {
            return path;
        }
        thread::sleep(Duration::from_millis(50));
    }
    panic!("diagnostic socket for pid {pid} did not appear within {timeout:?}");
}

fn assert_live_retained_heap(late: bool, stale: bool) {
    for framework in ["net9.0", "net10.0"] {
        let mut fixture = DotnetFixture::build_and_start_mode("heap", late, framework);
        let pid = fixture.pid();
        if stale {
            let path = std::env::temp_dir().join(format!(
                "dotnet-diagnostic-{pid}-0000000000-socket"
            ));
            let listener = UnixListener::bind(&path).unwrap();
            drop(listener);
            fixture.stale_path = Some(path);
        }
        let collector = TelemetryCollector::new();
        collector.start_collector(891, pid).unwrap();
        if late {
            let samples = wait_for_telemetry(&collector, 891, |samples| samples.len() >= 2);
            assert!(samples.iter().all(|sample| sample.gc_heap_bytes == 0));
            fs::write(fixture.temp.path().join("start"), b"").unwrap();
            fixture.wait_ready();
            assert_eq!(fixture.pid(), pid, "shell exec must retain the PID");
        }
        let samples = wait_for_telemetry(&collector, 891, |samples| {
            samples.iter().any(|sample| sample.gc_heap_bytes >= 16 * 1024 * 1024)
        });
        let before_gc = samples.last().unwrap().relative_ms;
        fs::write(fixture.temp.path().join("collect"), b"").unwrap();
        let reported = fixture.stdout_rx.as_ref().unwrap()
            .recv_timeout(Duration::from_secs(5)).expect("forced GC acknowledgement");
        let heap: u64 = reported.strip_prefix("COLLECTED ").unwrap().parse().unwrap();
        assert!(heap >= 16 * 1024 * 1024);
        let samples = wait_for_telemetry(&collector, 891, |samples| {
            samples.iter().any(|sample| sample.relative_ms > before_gc
                && sample.gc_generation == Some(2))
        });
        assert!(samples.iter().all(|sample| !sample.is_gap), "{samples:?}");
        let samples = wait_for_telemetry(&collector, 891, |samples| {
            samples.iter().any(|sample| sample.relative_ms >= before_gc + 2_000
                && sample.gc_heap_bytes.abs_diff(heap) < 1024 * 1024)
        });
        assert!(samples.last().unwrap().gc_heap_bytes < heap + 1024 * 1024, "{samples:?}");
        eprintln!("{framework} late={late} stale={stale} pid={pid} retained={} runtime_heap={heap} sampled_heap={} GC2_markers={} samples={}",
            16 * 1024 * 1024, samples.last().unwrap().gc_heap_bytes,
            samples.iter().filter(|sample| sample.gc_generation == Some(2)).count(), samples.len());
        collector.stop_collector(891);
        assert!(fixture.is_alive());
        if let Some(path) = &fixture.stale_path {
            assert!(path.exists(), "collector must not unlink a stale endpoint");
        }
    }
}

#[test]
fn live_dotnet_active_clr_reports_retained_heap_bytes_and_forced_gc() {
    assert_live_retained_heap(false, false);
}

#[test]
fn live_dotnet_same_pid_late_clr_reports_retained_heap_bytes_and_forced_gc() {
    assert_live_retained_heap(true, false);
}

#[test]
fn live_dotnet_same_pid_late_clr_skips_stale_first_socket_and_reports_heap_and_gc() {
    assert_live_retained_heap(true, true);
}

#[test]
fn live_dotnet_process_socket_telemetry_profiler_and_memory_snapshot() {
    let mut fixture = DotnetFixture::build_and_start("live");
    let pid = fixture.pid();
    let socket_path = wait_for_socket(pid, Duration::from_secs(10));
    assert!(socket_path
        .file_name()
        .and_then(|name| name.to_str())
        .is_some_and(|name| name.starts_with(&format!("dotnet-diagnostic-{pid}-"))
            && name.ends_with("-socket")));

    // Live telemetry collection with EventPipe counters + OS fallback.
    let collector = TelemetryCollector::with_interval(Duration::from_millis(150), 100);
    collector
        .start_collector(7, pid)
        .expect("start live telemetry collector");
    thread::sleep(Duration::from_millis(1_700));
    collector.set_paused(7, true);
    thread::sleep(Duration::from_millis(250));
    collector.set_paused(7, false);
    thread::sleep(Duration::from_millis(500));
    collector.stop_collector(7);

    let samples = collector.samples_in_range(7, 0, u64::MAX);
    assert!(
        samples.iter().filter(|sample| !sample.is_gap).count() >= 2,
        "expected live telemetry samples, got {samples:?}"
    );
    assert!(
        samples
            .iter()
            .any(|sample| !sample.is_gap && sample.process_memory_bytes > 1_000_000),
        "expected live process memory > 1MB, got {samples:?}"
    );
    assert!(
        samples
            .iter()
            .any(|sample| !sample.is_gap && sample.gc_heap_bytes > 0),
        "expected EventPipe GC heap counter samples, got {samples:?}"
    );
    assert!(
        samples.iter().any(|sample| sample.is_gap),
        "expected explicit gap sample after pause, got {samples:?}"
    );
    assert!(
        samples
            .iter()
            .filter(|sample| !sample.is_gap)
            .all(|sample| sample.cpu_percent_hundredths < 10_000_000),
        "CPU percent should be bounded"
    );
    assert!(fixture.is_alive(), "stopping collector must never kill target");

    let stale_path = std::env::temp_dir().join(format!(
        "dotnet-diagnostic-{pid}-0000000000-socket"
    ));
    leave_stale_socket(&stale_path);
    fixture.stale_path = Some(stale_path);

    // Live CPU profiler capture over the diagnostic socket.
    let profiler = CpuProfiler::with_capacity(10_000);
    profiler
        .start_recording(8, pid)
        .expect("start live CPU profiler");
    assert!(profiler.is_recording(8));
    thread::sleep(Duration::from_millis(900));
    profiler.stop_recording(8);
    assert!(!profiler.is_recording(8));
    let no_resolver = |_: &str, _: &str| None;
    let profile = profiler.build_snapshot(8, 0, u64::MAX, false, true, &no_resolver);
    assert!(
        profile.total_samples > 0,
        "expected live CPU profiler samples"
    );
    assert!(
        !profile.hot_paths.is_empty(),
        "expected live CPU profiler hot paths"
    );
    assert!(
        profile.hot_paths.iter().any(|node| !node.is_unresolved),
        "expected resolved live profiler symbols, got {:?}",
        profile.hot_paths
    );
    assert!(fixture.is_alive(), "stopping profiler must never kill target");

    // Live managed heap snapshot capture over EventPipe.
    let memory = MemorySnapshotManager::new();
    let snapshot = memory.take_snapshot(9, pid, 250);
    assert_eq!(
        snapshot.status, "complete",
        "live heap snapshot failed: {:?}",
        snapshot.error_message
    );
    assert_eq!(snapshot.error_message, None);
    assert!(snapshot.total_objects > 50, "unexpected object count {}", snapshot.total_objects);
    assert!(snapshot.total_heap_bytes > 10_000);
    let comparison = memory.compare_snapshots(
        9,
        snapshot.snapshot_id,
        None,
        Some("LeakyNode"),
        false,
    );
    assert_eq!(comparison.error_message, None);
    assert!(
        comparison.rows.iter().any(|row| row.type_name.contains("LeakyNode") && row.count >= 200),
        "expected LeakyNode rows, got {:?}",
        comparison.rows
    );
    assert!(fixture.is_alive(), "heap snapshot must never kill target");
    if let Some(path) = &fixture.stale_path {
        assert!(path.exists(), "stale socket must not be deleted");
    }
    fixture.stop();
}

// #998: the sampler reports a sleeping thread like a running one.
#[test]
fn live_cpu_profile_counts_cpu_time_and_not_sleep() {
    let mut fixture = DotnetFixture::build_and_start("cputime");
    let pid = fixture.pid();
    wait_for_socket(pid, Duration::from_secs(10));
    let profiler = CpuProfiler::with_capacity(100_000);
    profiler.start_recording(8, pid).unwrap();
    thread::sleep(Duration::from_millis(3_000));
    profiler.stop_recording(8);
    let snapshot = profiler.build_snapshot(8, 0, u64::MAX, false, true, &|_, _| None);
    fixture.stop();

    let total_ms = |name: &str| {
        fn find(nodes: &[mink_runtime::debug::model::CpuProfileNode], name: &str) -> f64 {
            nodes
                .iter()
                .map(|node| {
                    if node.function_name.ends_with(name) {
                        node.total_cpu_ms
                    } else {
                        find(&node.children, name)
                    }
                })
                .sum()
        }
        find(&snapshot.call_tree, name)
    };
    let (busy, idle) = (total_ms("Program.Spin"), total_ms("Program.Idle"));
    eprintln!("busy {busy} ms, sleeping {idle} ms");
    // One spinning thread for 3 s. Beside the rest of the suite it can get far
    // less than a whole core, so the floor only has to stand clear of sleeping.
    assert!((300.0..=3_300.0).contains(&busy), "busy thread: {busy} ms");
    assert!(idle < 100.0, "sleeping thread: {idle} ms");
}

// ---------------------------------------------------------------------------
// #833 CPU frame source navigation live fixture
// ---------------------------------------------------------------------------

struct CpuNavigationFixture {
    temp: TempDir,
    child: Child,
    start_file: PathBuf,
    twin_a: PathBuf,
    twin_b: PathBuf,
    twin_a_dll: PathBuf,
    twin_b_dll: PathBuf,
    twin_a_pdb: PathBuf,
    twin_b_pdb: PathBuf,
    pick_int_line_a: u32,
    pick_string_line_a: u32,
    kickoff_start_line_a: u32,
    kickoff_end_line_a: u32,
    pick_int_line_b: u32,
    pick_string_line_b: u32,
    kickoff_start_line_b: u32,
    kickoff_end_line_b: u32,
}

impl Drop for CpuNavigationFixture {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn line_containing(path: &Path, needle: &str) -> u32 {
    fs::read_to_string(path)
        .expect("read fixture source")
        .lines()
        .position(|line| line.contains(needle))
        .map(|index| index as u32 + 1)
        .unwrap_or_else(|| panic!("missing {needle} in {}", path.display()))
}

fn method_range(path: &Path, signature: &str) -> (u32, u32) {
    let text = fs::read_to_string(path).expect("read fixture source");
    let lines: Vec<&str> = text.lines().collect();
    let start = lines
        .iter()
        .position(|line| line.contains(signature))
        .expect("method signature line");
    let mut end = start;
    let mut braces = 0i32;
    let mut saw_open = false;
    for (index, line) in lines.iter().enumerate().skip(start) {
        for character in line.chars() {
            if character == '{' {
                braces += 1;
                saw_open = true;
            } else if character == '}' {
                braces -= 1;
            }
        }
        end = index;
        if saw_open && braces <= 0 {
            break;
        }
    }
    (start as u32 + 1, end as u32 + 1)
}

fn build_csharp_debug_project(
    dir: &Path,
    project_name: &str,
    csproj: &str,
    source_name: &str,
    source: &str,
) {
    fs::create_dir_all(dir).unwrap();
    fs::write(dir.join(project_name), csproj).unwrap();
    fs::write(
        dir.join("NuGet.config"),
        "<configuration><packageSources><clear /></packageSources></configuration>",
    )
    .unwrap();
    fs::write(dir.join(source_name), source).unwrap();
    let build = Command::new("dotnet")
        .args([
            "build",
            "-c",
            "Debug",
            "--nologo",
            "-v:q",
            "-p:RestoreIgnoreFailedSources=true",
        ])
        .current_dir(dir)
        .env("DOTNET_CLI_TELEMETRY_OPTOUT", "1")
        .env("DOTNET_NOLOGO", "1")
        .env("DOTNET_SKIP_FIRST_TIME_EXPERIENCE", "1")
        .output()
        .expect("run dotnet build");
    assert!(
        build.status.success(),
        "dotnet build in {} failed:\nstdout:\n{}\nstderr:\n{}",
        dir.display(),
        String::from_utf8_lossy(&build.stdout),
        String::from_utf8_lossy(&build.stderr)
    );
}

fn twin_project(assembly_name: &str) -> String {
    format!(
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
    <Nullable>disable</Nullable>
    <ImplicitUsings>enable</ImplicitUsings>
    <AssemblyName>{assembly_name}</AssemblyName>
  </PropertyGroup>
</Project>
"#
    )
}

fn twin_source(extra_leading_lines: usize) -> String {
    format!(
        "{}namespace Twin;\npublic class Worker\n{{\n    public int Pick(int x) {{ int sum = 0; for (int i = 0; i < 120000; i++) {{ sum += (i ^ x) * 3; }} return sum; }}\n    public int Pick(string x) {{ int sum = x.Length; for (int i = 0; i < 100000; i++) {{ sum += (i + x.Length) * 5; }} return sum; }}\n    public async Task<int> KickoffAsync(int x)\n    {{\n        int sum = 0;\n        for (int i = 0; i < 12000; i++) {{ sum += (i ^ x) * 7; }}\n        await Task.Yield();\n        for (int i = 0; i < 12000; i++) {{ sum += i * 3; }}\n        return sum;\n    }}\n}}\n",
        "\n".repeat(extra_leading_lines)
    )
}

fn build_cpu_navigation_fixture() -> CpuNavigationFixture {
    let temp = TempDir::new("cpu-nav");
    let twin_a_dir = temp.path().join("TwinA");
    let twin_b_dir = temp.path().join("TwinB");
    let app_dir = temp.path().join("App");
    build_csharp_debug_project(
        &twin_a_dir,
        "Twin.csproj",
        &twin_project("Twin"),
        "Twin.cs",
        &twin_source(0),
    );
    build_csharp_debug_project(
        &twin_b_dir,
        "Twin.csproj",
        &twin_project("Twin"),
        "Twin.cs",
        &twin_source(4),
    );
    let twin_a_dll = twin_a_dir.join("bin/Debug/net9.0/Twin.dll");
    let twin_b_dll = twin_b_dir.join("bin/Debug/net9.0/Twin.dll");
    let twin_a_pdb = twin_a_dir.join("bin/Debug/net9.0/Twin.pdb");
    let twin_b_pdb = twin_b_dir.join("bin/Debug/net9.0/Twin.pdb");
    let twin_a = twin_a_dir.join("Twin.cs");
    let twin_b = twin_b_dir.join("Twin.cs");
    assert!(twin_a_dll.is_file() && twin_a_pdb.is_file());
    assert!(twin_b_dll.is_file() && twin_b_pdb.is_file());

    build_csharp_debug_project(
        &app_dir,
        "App.csproj",
        &twin_project("App").replace("<TargetFramework>", "<OutputType>Exe</OutputType><TargetFramework>"),
        "Program.cs",
        r#"using System;
using System.IO;
using System.Reflection;
using System.Runtime.Loader;
using System.Threading.Tasks;

sealed class TwinContext : AssemblyLoadContext
{
    public TwinContext(string name) : base(name, false) { }
    protected override Assembly Load(AssemblyName name) => null;
}

class Program
{
    static void Main(string[] args)
    {
        var workers = new (object Worker, MethodInfo PickInt, MethodInfo PickString, MethodInfo Kickoff)[args.Length];
        for (int index = 0; index < args.Length; index++)
        {
            var context = new TwinContext("twin-" + index);
            var assembly = context.LoadFromAssemblyPath(Path.GetFullPath(args[index]));
            var type = assembly.GetType("Twin.Worker");
            workers[index] = (
                Activator.CreateInstance(type),
                type.GetMethod("Pick", new[] { typeof(int) }),
                type.GetMethod("Pick", new[] { typeof(string) }),
                type.GetMethod("KickoffAsync", new[] { typeof(int) }));
        }
        Console.WriteLine("READY");
        Console.Out.Flush();
        while (!File.Exists("start")) Thread.Sleep(5);
        long accumulator = 0;
        int counter = 0;
        while (true)
        {
            foreach (var worker in workers)
            {
                accumulator += (int)worker.PickInt.Invoke(worker.Worker, new object[] { counter + 1 });
                accumulator += (int)worker.PickString.Invoke(worker.Worker, new object[] { "abc" });
                var task = (Task<int>)worker.Kickoff.Invoke(worker.Worker, new object[] { counter + 2 });
                accumulator += task.GetAwaiter().GetResult();
            }
            counter++;
            if (accumulator == long.MinValue) Console.WriteLine(accumulator);
        }
    }
}
"#,
    );
    let app_dll = app_dir.join("bin/Debug/net9.0/App.dll");
    assert!(app_dll.is_file());
    let mut child = Command::new("dotnet")
        .arg(&app_dll)
        .arg(&twin_a_dll)
        .arg(&twin_b_dll)
        .current_dir(&app_dir)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("spawn CPU navigation fixture");
    let stdout = child.stdout.take().expect("piped stdout");
    let (tx, rx) = mpsc::channel();
    thread::spawn(move || {
        use std::io::BufRead;
        let reader = std::io::BufReader::new(stdout);
        for line in reader.lines().map_while(Result::ok) {
            if tx.send(line).is_err() {
                break;
            }
        }
    });
    let deadline = Instant::now() + Duration::from_secs(15);
    let mut ready = false;
    while Instant::now() < deadline {
        match rx.recv_timeout(Duration::from_millis(100)) {
            Ok(line) if line.contains("READY") => {
                ready = true;
                break;
            }
            Ok(_) => {}
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => break,
        }
    }
    assert!(ready, "CPU navigation fixture did not become ready");
    let start_file = app_dir.join("start");
    let kickoff_a = method_range(&twin_a, "KickoffAsync");
    let kickoff_b = method_range(&twin_b, "KickoffAsync");
    CpuNavigationFixture {
        temp,
        child,
        start_file,
        twin_a,
        twin_b,
        twin_a_dll,
        twin_b_dll,
        twin_a_pdb,
        twin_b_pdb,
        pick_int_line_a: line_containing(&twin_a_dir.join("Twin.cs"), "Pick(int x)"),
        pick_string_line_a: line_containing(&twin_a_dir.join("Twin.cs"), "Pick(string x)"),
        kickoff_start_line_a: kickoff_a.0,
        kickoff_end_line_a: kickoff_a.1,
        pick_int_line_b: line_containing(&twin_b_dir.join("Twin.cs"), "Pick(int x)"),
        pick_string_line_b: line_containing(&twin_b_dir.join("Twin.cs"), "Pick(string x)"),
        kickoff_start_line_b: kickoff_b.0,
        kickoff_end_line_b: kickoff_b.1,
    }
}

fn collect_cpu_nodes<'a>(
    nodes: &'a [mink_runtime::debug::model::CpuProfileNode],
    out: &mut Vec<&'a mink_runtime::debug::model::CpuProfileNode>,
) {
    for node in nodes {
        out.push(node);
        collect_cpu_nodes(&node.children, out);
    }
}

#[test]
fn cpu_frame_source_navigation_resolves_live_identity_async_overloads_and_rejects_mismatch() {
    let fixture = build_cpu_navigation_fixture();
    let profiler = CpuProfiler::with_capacity(40_000);
    profiler
        .start_recording(833, fixture.child.id())
        .expect("start CPU profiler");
    thread::sleep(Duration::from_millis(150));
    fs::write(&fixture.start_file, "go").unwrap();
    thread::sleep(Duration::from_millis(900));
    profiler.stop_recording(833);
    let no_resolver = |_: &str, _: &str| None;
    let snapshot = profiler.build_snapshot(833, 0, u64::MAX, false, true, &no_resolver);
    assert!(snapshot.total_samples > 0, "expected live CPU samples");

    let mut call_tree_nodes = Vec::new();
    collect_cpu_nodes(&snapshot.call_tree, &mut call_tree_nodes);
    let mut hot_path_nodes = Vec::new();
    collect_cpu_nodes(&snapshot.hot_paths, &mut hot_path_nodes);
    for surface in [&call_tree_nodes, &hot_path_nodes] {
        assert!(
            surface.iter().any(|node| node.source_identity.is_some()
                && (node.function_name.contains("Pick")
                    || node.function_name.contains("KickoffAsync")
                    || node.function_name.contains("MoveNext"))),
            "expected identity-bearing Twin worker nodes, got {:?}",
            surface
                .iter()
                .map(|node| (&node.function_name, &node.module_name, &node.source_identity))
                .collect::<Vec<_>>()
        );
    }

    let canonical_a = fs::canonicalize(&fixture.twin_a).unwrap();
    let canonical_b = fs::canonicalize(&fixture.twin_b).unwrap();
    let resolve = |node: &mink_runtime::debug::model::CpuProfileNode| {
        profiler.resolve_cpu_frame_source(
            833,
            node.source_identity.clone(),
            node.is_external_code,
            node.is_unresolved,
        )
    };
    let mut resolved_pick_paths = std::collections::BTreeSet::new();
    let mut resolved_pick_lines_a = std::collections::BTreeSet::new();
    let mut resolved_pick_lines_b = std::collections::BTreeSet::new();
    let mut async_resolved = 0usize;
    let mut resolved_call_tree = 0usize;
    let mut resolved_hot_path = 0usize;
    let mut mismatch_node = None;
    for node in call_tree_nodes.iter().chain(hot_path_nodes.iter()) {
        if node.is_external_code {
            let resolution = resolve(node);
            assert_eq!(
                resolution.unavailable_reason,
                Some(CpuFrameSourceUnavailableReason::ExternalCode),
                "external node should return explicit external reason: {resolution:?}"
            );
            continue;
        }
        if node.is_unresolved {
            let resolution = resolve(node);
            assert_eq!(
                resolution.unavailable_reason,
                Some(CpuFrameSourceUnavailableReason::UnresolvedFrame),
                "unresolved node should return explicit unresolved reason: {resolution:?}"
            );
            continue;
        }
        if node.function_name.contains(".Pick") && node.source_identity.is_some() {
            let resolution = resolve(node);
            let location = resolution.location.as_ref().unwrap_or_else(|| {
                panic!("Pick node should resolve: {node:?} -> {resolution:?}")
            });
            let path = PathBuf::from(&location.file_path);
            if path == canonical_a {
                resolved_pick_paths.insert("A");
                resolved_pick_lines_a.insert(location.line);
                if mismatch_node.is_none() {
                    mismatch_node = Some(node.source_identity.clone().unwrap());
                }
            } else if path == canonical_b {
                resolved_pick_paths.insert("B");
                resolved_pick_lines_b.insert(location.line);
            } else {
                panic!("unexpected Pick source path {}", location.file_path);
            }
            assert!(!location.module_mvid.is_empty());
        }
        if node.source_identity.is_some()
            && node.function_name.contains("<KickoffAsync>")
            && node.function_name.ends_with(".MoveNext")
        {
            let resolution = resolve(node);
            let location = resolution
                .location
                .as_ref()
                .unwrap_or_else(|| panic!("async node should resolve: {node:?} -> {resolution:?}"));
            let path = PathBuf::from(&location.file_path);
            let (start, end) = if path == canonical_a {
                (fixture.kickoff_start_line_a, fixture.kickoff_end_line_a)
            } else if path == canonical_b {
                (fixture.kickoff_start_line_b, fixture.kickoff_end_line_b)
            } else {
                panic!("unexpected async source path {}", location.file_path);
            };
            assert!(
                location.is_async_state_machine,
                "async state machine mapping expected: {resolution:?}"
            );
            assert!(
                (start..=end).contains(&location.line),
                "async frame mapped to {} line {} outside KickoffAsync [{start}, {end}]",
                location.file_path,
                location.line
            );
            async_resolved += 1;
        }
        if node.source_identity.is_some() && !node.is_external_code && !node.is_unresolved {
            let resolution = resolve(node);
            if resolution.resolved {
                if call_tree_nodes.iter().any(|candidate| std::ptr::eq(*candidate, *node)) {
                    resolved_call_tree += 1;
                } else {
                    resolved_hot_path += 1;
                }
            }
        }
    }
    assert_eq!(
        resolved_pick_paths.len(),
        2,
        "both same-named Twin assemblies should resolve to their own source: lines A={resolved_pick_lines_a:?} B={resolved_pick_lines_b:?}"
    );
    assert!(resolved_pick_lines_a.contains(&fixture.pick_int_line_a));
    assert!(resolved_pick_lines_a.contains(&fixture.pick_string_line_a));
    assert!(resolved_pick_lines_b.contains(&fixture.pick_int_line_b));
    assert!(resolved_pick_lines_b.contains(&fixture.pick_string_line_b));
    assert!(async_resolved > 0, "expected resolved async state machine node");
    assert!(resolved_call_tree > 0, "expected resolved call-tree node");
    assert!(resolved_hot_path > 0, "expected resolved hot-path node");

    let mock_unresolved =
        profiler.resolve_cpu_frame_source(833, None, false, true);
    assert_eq!(
        mock_unresolved.unavailable_reason,
        Some(CpuFrameSourceUnavailableReason::UnresolvedFrame)
    );
    let mock_external = profiler.resolve_cpu_frame_source(833, None, true, false);
    assert_eq!(
        mock_external.unavailable_reason,
        Some(CpuFrameSourceUnavailableReason::ExternalCode)
    );
    let missing_identity = profiler.resolve_cpu_frame_source(833, None, false, false);
    assert_eq!(
        missing_identity.unavailable_reason,
        Some(CpuFrameSourceUnavailableReason::MissingIdentity)
    );

    let identity = mismatch_node.expect("TwinA Pick identity");
    let a_source_node_identity = identity.clone();
    let resolve_identity = |identity: &mink_runtime::debug::model::CpuFrameSourceIdentity| {
        profiler.resolve_cpu_frame_source(833, Some(identity.clone()), false, false)
    };
    let original_resolution = resolve_identity(&identity);
    assert!(original_resolution.resolved, "{original_resolution:?}");
    let backup_pdb = fixture.temp.path().join("TwinA.pdb.backup");
    fs::copy(&fixture.twin_a_pdb, &backup_pdb).unwrap();
    thread::sleep(Duration::from_millis(25));
    fs::copy(&fixture.twin_b_pdb, &fixture.twin_a_pdb).unwrap();
    let mismatched_pdb = resolve_identity(&a_source_node_identity);
    assert_eq!(
        mismatched_pdb.unavailable_reason,
        Some(CpuFrameSourceUnavailableReason::PdbMismatch),
        "mismatched sidecar PDB must be rejected: {mismatched_pdb:?}"
    );
    thread::sleep(Duration::from_millis(25));
    fs::copy(&backup_pdb, &fixture.twin_a_pdb).unwrap();
    let restored_pdb = resolve_identity(&a_source_node_identity);
    assert!(restored_pdb.resolved, "restored PDB should resolve: {restored_pdb:?}");
    thread::sleep(Duration::from_millis(25));
    fs::copy(&fixture.twin_b_dll, &fixture.twin_a_dll).unwrap();
    let replaced_module = resolve_identity(&a_source_node_identity);
    assert_eq!(
        replaced_module.unavailable_reason,
        Some(CpuFrameSourceUnavailableReason::ModuleIdentityMismatch),
        "replaced module PE identity must be rejected: {replaced_module:?}"
    );
}

// #995: with live telemetry attached, the runtime stopped naming types after
// the first snapshot and rows read `Type#0x…`.
#[test]
fn live_heap_snapshots_keep_type_names_while_telemetry_runs() {
    let mut fixture = DotnetFixture::build_and_start("names");
    let pid = fixture.pid();
    wait_for_socket(pid, Duration::from_secs(10));
    let collector = TelemetryCollector::with_interval(Duration::from_millis(150), 100);
    collector.start_collector(7, pid).expect("start telemetry");
    wait_for_telemetry(&collector, 7, |samples| samples.iter().any(|sample| !sample.is_gap));
    let memory = MemorySnapshotManager::new();
    for round in 0..3 {
        let snapshot = memory.take_snapshot(9, pid, 1);
        assert_eq!(snapshot.status, "complete", "{:?}", snapshot.error_message);
        let rows = memory
            .compare_snapshots(9, snapshot.snapshot_id, None, None, false)
            .rows;
        assert!(
            rows.iter().any(|row| row.type_name.contains("LeakyNode")),
            "round {round}: {rows:?}"
        );
        assert!(
            rows.iter().all(|row| !row.type_name.starts_with("Type#")),
            "round {round}: {rows:?}"
        );
    }
    collector.stop_collector(7);
    fixture.stop();
}



// #1022: framework types such as nested `RuntimeTypeCache` or generic
// `Entry[...]` arrive from BulkType without namespaces. Hide System Types must
// classify them by their defining framework module, while keeping application
// types without a namespace (including app generics and arrays) visible.
#[test]
fn live_heap_hide_system_types_uses_defining_module_and_keeps_app_generics_and_arrays() {
    let mut fixture = DotnetFixture::build_and_start_mode("hide-system", false, "net10.0");
    let pid = fixture.pid();
    wait_for_socket(pid, Duration::from_secs(10));
    let memory = MemorySnapshotManager::new();
    let snapshot = memory.take_snapshot(9, pid, 1);
    assert_eq!(snapshot.status, "complete", "{:?}", snapshot.error_message);

    let all = memory
        .compare_snapshots(9, snapshot.snapshot_id, None, None, false)
        .rows;
    for name in [
        "RuntimeTypeCache",
        "OverrideEventProvider",
        "Entry[System.Int32,System.Diagnostics.Tracing.EventSource+EventMetadata][]",
        "System.String",
    ] {
        let row = all
            .iter()
            .find(|row| row.type_name == name)
            .unwrap_or_else(|| panic!("missing row {name}; rows={all:?}"));
        assert!(row.is_system_type, "{name} must be a system type");
    }
    for name in [
        "LeakyNode",
        "LeakyNode[]",
        "Box`1[System.Int32]",
        "GlobalThing[]",
    ] {
        let row = all
            .iter()
            .find(|row| row.type_name == name)
            .unwrap_or_else(|| panic!("missing row {name}; rows={all:?}"));
        assert!(!row.is_system_type, "{name} must stay visible");
    }

    let hidden = memory
        .compare_snapshots(9, snapshot.snapshot_id, None, None, true)
        .rows;
    assert!(
        hidden.iter().all(|row| !row.is_system_type),
        "Hide System Types returned system rows: {hidden:?}"
    );
    for name in [
        "RuntimeTypeCache",
        "OverrideEventProvider",
        "System.String",
    ] {
        assert!(
            hidden.iter().all(|row| row.type_name != name),
            "{name} must be hidden"
        );
    }
    assert!(!hidden
        .iter()
        .any(|row| row.type_name.starts_with("Entry[") || row.type_name.starts_with("Slot[")));
    for name in [
        "LeakyNode",
        "LeakyNode[]",
        "Box`1[System.Int32]",
        "GlobalThing[]",
    ] {
        assert!(
            hidden.iter().any(|row| row.type_name == name),
            "{name} must stay visible; hidden rows={hidden:?}"
        );
    }
    fixture.stop();
}
fn build_mink_hook_for_test(root: &Path) -> PathBuf {
    let repo_root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
    let source = fs::read_to_string(
        repo_root.join("tools/hot-reload/MinkHotReloadHook/StartupHook.cs"),
    )
    .expect("read MinkHotReloadHook source");
    let hook_dir = root.join("hookproj");
    fs::create_dir_all(&hook_dir).unwrap();
    fs::write(hook_dir.join("StartupHook.cs"), source).unwrap();
    fs::write(
        hook_dir.join("MinkHotReloadHook.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net10.0</TargetFramework>
    <AssemblyName>MinkHotReloadHook</AssemblyName>
    <RootNamespace>MinkHotReloadHook</RootNamespace>
    <ImplicitUsings>disable</ImplicitUsings>
    <Nullable>enable</Nullable>
    <DebugType>none</DebugType>
    <DebugSymbols>false</DebugSymbols>
  </PropertyGroup>
</Project>
"#,
    )
    .unwrap();
    fs::write(
        hook_dir.join("NuGet.config"),
        "<configuration><packageSources><clear /></packageSources></configuration>",
    )
    .unwrap();
    let build = Command::new("dotnet")
        .args([
            "build",
            "-c",
            "Debug",
            "--nologo",
            "-v:q",
            "-p:RestoreIgnoreFailedSources=true",
        ])
        .current_dir(&hook_dir)
        .env("DOTNET_CLI_TELEMETRY_OPTOUT", "1")
        .env("DOTNET_NOLOGO", "1")
        .env("DOTNET_SKIP_FIRST_TIME_EXPERIENCE", "1")
        .output()
        .expect("run dotnet build for hook");
    assert!(
        build.status.success(),
        "hook build failed:\nstdout:\n{}\nstderr:\n{}",
        String::from_utf8_lossy(&build.stdout),
        String::from_utf8_lossy(&build.stderr)
    );
    let hook = hook_dir.join("bin/Debug/net10.0/MinkHotReloadHook.dll");
    assert!(hook.is_file(), "missing built hook at {}", hook.display());
    hook
}

// #1030: Mink's injected startup hook module contains compiler-generated
// closure types without a namespace. Hide System Types must classify them by
// defining module while keeping the app's own closure type visible.
#[test]
fn live_heap_hide_system_types_hides_injected_hook_closure_and_keeps_app_closure() {
    let mut fixture = DotnetFixture::build_and_start_mode("hook-hide", false, "net10.0");
    fixture.stop();
    let hook_dll = build_mink_hook_for_test(fixture.temp.path());
    let socket_path = fixture.temp.path().join("hook.sock");
    let listener = UnixListener::bind(&socket_path).unwrap();
    let child = Command::new("dotnet")
        .arg(&fixture.app_dll)
        .current_dir(fixture.temp.path())
        .env("DOTNET_STARTUP_HOOKS", &hook_dll)
        .env("MINK_HOT_RELOAD_SOCKET", &socket_path)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("spawn dotnet app with injected hook");
    fixture.child = Some(child);
    // Keep the hook's background thread (and its display-class object) alive.
    let _connection = listener.accept().unwrap().0;
    thread::sleep(Duration::from_millis(200));

    let pid = fixture.pid();
    let memory = MemorySnapshotManager::new();
    let snapshot = memory.take_snapshot(9, pid, 1);
    assert_eq!(snapshot.status, "complete", "{:?}", snapshot.error_message);
    let all = memory
        .compare_snapshots(9, snapshot.snapshot_id, None, None, false)
        .rows;
    let hook_closure = all
        .iter()
        .find(|row| row.type_name == "<>c__DisplayClass2_0")
        .unwrap_or_else(|| panic!("missing hook closure; rows={all:?}"));
    assert!(
        hook_closure.is_system_type,
        "hook closure must be classified as a Mink helper: {hook_closure:?}"
    );
    let app_closure = all
        .iter()
        .find(|row| row.type_name == "<>c__DisplayClass3_0")
        .unwrap_or_else(|| panic!("missing app closure; rows={all:?}"));
    assert!(
        !app_closure.is_system_type,
        "app closure must stay visible: {app_closure:?}"
    );

    let hidden = memory
        .compare_snapshots(9, snapshot.snapshot_id, None, None, true)
        .rows;
    assert!(
        hidden
            .iter()
            .all(|row| row.type_name != "<>c__DisplayClass2_0"),
        "hook closure must be hidden: {hidden:?}"
    );
    assert!(
        hidden
            .iter()
            .any(|row| row.type_name == "<>c__DisplayClass3_0"),
        "app closure must remain visible: {hidden:?}"
    );
    fixture.stop();
}

#[test]
fn memory_snapshot_first_snapshot_has_no_row_growth_and_real_comparison_tracks_changes() {
    let manager = MemorySnapshotManager::new();
    let snap1 = manager.record_parsed_heap_snapshot(
        1,
        4242,
        100,
        vec![
            HeapSnapshotObject::new(0x1000, "MyApp.Keep", 10),
            HeapSnapshotObject::new(0x2000, "MyApp.Removed", 10),
            HeapSnapshotObject::new(0x2001, "MyApp.Removed", 10),
        ],
        Vec::new(),
        Vec::new(),
    );

    // First snapshot (no baseline): card and table both show no change.
    let first = manager.compare_snapshots(1, snap1.snapshot_id, None, None, false);
    assert_eq!(first.error_message, None);
    assert_eq!(first.rows.len(), 2);
    for row in &first.rows {
        assert_eq!(row.count_diff, 0, "row={row:?}");
        assert_eq!(row.size_diff, 0, "row={row:?}");
        assert!(!row.is_new_type, "row={row:?}");
    }
    let keep = row_for(&first, "MyApp.Keep").unwrap();
    assert_eq!(keep.count, 1);
    assert_eq!(keep.shallow_size_bytes, 10);
    let removed = row_for(&first, "MyApp.Removed").unwrap();
    assert_eq!(removed.count, 2);
    assert_eq!(removed.shallow_size_bytes, 20);

    // Real comparison: unchanged, new, and removed types keep their deltas.
    let snap2 = manager.record_parsed_heap_snapshot(
        1,
        4242,
        200,
        vec![
            HeapSnapshotObject::new(0x1000, "MyApp.Keep", 10),
            HeapSnapshotObject::new(0x3000, "MyApp.New", 16),
        ],
        Vec::new(),
        Vec::new(),
    );
    let diff = manager.compare_snapshots(
        1,
        snap2.snapshot_id,
        Some(snap1.snapshot_id),
        None,
        false,
    );
    assert_eq!(diff.error_message, None);
    let keep = row_for(&diff, "MyApp.Keep").unwrap();
    assert_eq!((keep.count_diff, keep.size_diff, keep.is_new_type), (0, 0, false));
    let new = row_for(&diff, "MyApp.New").unwrap();
    assert_eq!((new.count_diff, new.size_diff, new.is_new_type), (1, 16, true));
    let removed = row_for(&diff, "MyApp.Removed").unwrap();
    assert_eq!(removed.count, 0);
    assert_eq!((removed.count_diff, removed.size_diff, removed.is_new_type), (-2, -20, false));

    // Unknown baseline remains an error with no rows (not the first-snapshot bug).
    let unknown = manager.compare_snapshots(
        1,
        snap2.snapshot_id,
        Some(999),
        None,
        false,
    );
    assert!(unknown.rows.is_empty());
    assert!(unknown
        .error_message
        .as_deref()
        .is_some_and(|message| message.contains("Baseline snapshot 999 was not found")));
}
