//! Tests for DAP transport, process discovery, and multi-session lifecycle
//! (#116, #117, #122, #126, #821, #822).

use std::collections::VecDeque;
use std::io::{self, Read, Write};
use std::os::unix::net::UnixListener;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};

use mink_runtime::debug::breakpoints::canonicalize_or_normalize;
use mink_runtime::debug::dap::{
    DapClient, DapError, DapEvent, DapExceptionFilterOption, DapFunctionBreakpoint,
    DapSourceBreakpoint, MAX_QUEUED_OUTPUT_EVENTS,
};
use mink_runtime::debug::model::{
    BreakpointUpdateEvent, DebugAttachRequest, DebugEnvVar, DebugLaunchRequest,
    DebugSessionOwnership, DebugSessionSnapshot, DebugSessionStage, DebugStopReason,
    FunctionBreakpointSpec, HitCountOperator, SourceBreakpointSpec,
};
use mink_runtime::debug::processes::{
    ProcessSort, architecture_for_path, build_process_infos, diagnostic_socket_map_in,
    filter_processes, host_architecture, list_processes, list_processes_filtered,
    parse_macho_architecture, parse_ps_output, verify_process_attachable,
};
use mink_runtime::debug::session::DebugSessionManager;
use mink_runtime::events::{Event, subscribe, unsubscribe};

// ---------------------------------------------------------------------------
// Shared helpers
// ---------------------------------------------------------------------------

fn write_frame(writer: &mut impl Write, value: &Value, delimiter: &str) -> io::Result<()> {
    let body = serde_json::to_vec(value).unwrap();
    write!(writer, "Content-Length: {}{delimiter}", body.len())?;
    writer.write_all(&body)?;
    writer.flush()
}

fn write_frame_chunked(
    writer: &mut impl Write,
    value: &Value,
    delimiter: &str,
    chunk: usize,
) -> io::Result<()> {
    let body = serde_json::to_vec(value).unwrap();
    let header = format!("Content-Length: {}{delimiter}", body.len());
    for piece in header.as_bytes().chunks(chunk.min(header.len().max(1))) {
        writer.write_all(piece)?;
        writer.flush()?;
    }
    for piece in body.chunks(chunk) {
        writer.write_all(piece)?;
        writer.flush()?;
    }
    Ok(())
}

fn read_frame(reader: &mut impl Read) -> Option<Value> {
    let mut header = Vec::new();
    let mut byte = [0u8; 1];
    loop {
        match reader.read(&mut byte) {
            Ok(0) => return None,
            Ok(_) => {
                header.push(byte[0]);
                if header.ends_with(b"\r\n\r\n") || header.ends_with(b"\n\n") {
                    break;
                }
            }
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            Err(_) => return None,
        }
    }
    let text = String::from_utf8_lossy(&header);
    let length = text.lines().find_map(|line| {
        let (key, value) = line.split_once(':')?;
        if key.trim().eq_ignore_ascii_case("content-length") {
            value.trim().parse::<usize>().ok()
        } else {
            None
        }
    })?;
    let mut body = vec![0u8; length];
    reader.read_exact(&mut body).ok()?;
    serde_json::from_slice(&body).ok()
}

struct ChunkedReader<R> {
    inner: R,
    max: usize,
}

impl<R: Read> Read for ChunkedReader<R> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let limit = buf.len().min(self.max);
        self.inner.read(&mut buf[..limit])
    }
}

fn mock_response(request: &Value, body: Value) -> Value {
    json!({
        "seq": request.get("seq").and_then(Value::as_i64).unwrap_or(1) + 1000,
        "type": "response",
        "request_seq": request["seq"],
        "success": true,
        "command": request["command"],
        "body": body,
    })
}

fn wait_until(mut predicate: impl FnMut() -> bool, timeout: Duration) -> bool {
    let deadline = Instant::now() + timeout;
    while Instant::now() < deadline {
        if predicate() {
            return true;
        }
        thread::sleep(Duration::from_millis(5));
    }
    predicate()
}

fn pid_alive(pid: i32) -> bool {
    if pid <= 0 {
        return false;
    }
    let result = unsafe { libc::kill(pid, 0) };
    if result == 0 {
        true
    } else {
        io::Error::last_os_error().raw_os_error() != Some(libc::ESRCH)
    }
}

struct TempDir {
    path: std::path::PathBuf,
}

impl TempDir {
    fn new(label: &str) -> Self {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let path = std::env::temp_dir().join(format!(
            "mink-debug-session-{label}-{}-{nanos}",
            std::process::id()
        ));
        std::fs::create_dir_all(&path).expect("create temp dir");
        Self {
            path: std::fs::canonicalize(&path).unwrap_or(path),
        }
    }

    fn path(&self) -> &std::path::Path {
        &self.path
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

fn write_script(dir: &std::path::Path, name: &str, body: &str) -> std::path::PathBuf {
    use std::os::unix::fs::PermissionsExt;
    std::fs::create_dir_all(dir).expect("create script dir");
    let path = dir.join(name);
    std::fs::write(&path, format!("#!/bin/sh\n{body}\n")).expect("write script");
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).expect("chmod");
    path
}

// ---------------------------------------------------------------------------
// DAP client transport tests
// ---------------------------------------------------------------------------

#[test]
fn dap_framing_supports_crlf_lf_large_body_and_partial_reads() {
    let (client_reader, mut server_writer) = io::pipe().expect("pipe");
    let (mut server_reader, client_writer) = io::pipe().expect("pipe");
    let client = DapClient::from_streams(
        ChunkedReader {
            inner: client_reader,
            max: 3,
        },
        client_writer,
    );
    let outputs = Arc::new(Mutex::new(Vec::<String>::new()));
    let outputs_for_cb = outputs.clone();
    client.on_event(move |event| {
        if let DapEvent::Output(output) = event {
            outputs_for_cb.lock().unwrap().push(output.output);
        }
    });

    let server = thread::spawn(move || {
        let request = read_frame(&mut server_reader).expect("initialize request");
        assert_eq!(request["command"], "initialize");
        // Event with CRLF framing and a large body split across writes.
        let large_output = "x".repeat(150_000);
        write_frame_chunked(
            &mut server_writer,
            &json!({
                "seq": 1,
                "type": "event",
                "event": "output",
                "body": {"category": "stdout", "output": large_output},
            }),
            "\r\n\r\n",
            1024,
        )
        .unwrap();
        // Response with LF-only framing.
        let huge_padding = "y".repeat(80_000);
        write_frame_chunked(
            &mut server_writer,
            &mock_response(
                &request,
                json!({
                    "capabilities": {
                        "supportsConfigurationDoneRequest": true,
                        "supportsConditionalBreakpoints": true,
                    },
                    "padding": huge_padding,
                }),
            ),
            "\n\n",
            2048,
        )
        .unwrap();
    });

    let caps = client.initialize("coreclr").expect("initialize");
    assert!(caps.supports_configuration_done);
    assert!(caps.supports_conditional_breakpoints);
    assert!(wait_until(
        || {
            outputs
                .lock()
                .unwrap()
                .first()
                .is_some_and(|text| text.len() == 150_000)
        },
        Duration::from_secs(3)
    ));
    assert_eq!(outputs.lock().unwrap()[0].len(), 150_000);
    server.join().expect("server join");
}

#[test]
fn dap_output_flood_drops_oldest_lines_and_still_delivers_responses() {
    let (client_reader, mut server_writer) = io::pipe().expect("pipe");
    let (mut server_reader, client_writer) = io::pipe().expect("pipe");
    let client = DapClient::from_streams(client_reader, client_writer);
    let outputs = Arc::new(Mutex::new(Vec::<String>::new()));
    let gate = Arc::new((Mutex::new(false), Condvar::new()));
    let first_output = Arc::new(Mutex::new(true));
    let outputs_cb = Arc::clone(&outputs);
    let gate_cb = Arc::clone(&gate);
    let first_cb = Arc::clone(&first_output);
    client.on_event(move |event| {
        if let DapEvent::Output(output) = event {
            let block = {
                let mut first = first_cb.lock().unwrap();
                std::mem::take(&mut *first)
            };
            if block {
                let (lock, cv) = &*gate_cb;
                let mut released = lock.lock().unwrap();
                while !*released {
                    released = cv.wait(released).unwrap();
                }
            }
            outputs_cb.lock().unwrap().push(output.output);
        }
    });
    let flood_lines = MAX_QUEUED_OUTPUT_EVENTS + 25;
    let server = thread::spawn(move || {
        for index in 0..flood_lines {
            write_frame(
                &mut server_writer,
                &json!({
                    "seq": index + 1,
                    "type": "event",
                    "event": "output",
                    "body": {"category": "stdout", "output": format!("line {index}\n")}
                }),
                "\r\n\r\n",
            )
            .unwrap();
        }
        let request = read_frame(&mut server_reader).expect("initialize request");
        assert_eq!(request["command"], "initialize");
        write_frame(
            &mut server_writer,
            &mock_response(&request, json!({"capabilities": {}})),
            "\r\n\r\n",
        )
        .unwrap();
    });
    client.set_request_timeout(Duration::from_secs(5));
    // The response arrives while the dispatcher callback is blocked and the
    // output backlog is full; the non-blocking queue must not deadlock it.
    let capabilities = client.initialize("coreclr").expect("response during output flood");
    assert!(!capabilities.supports_configuration_done);
    server.join().expect("server join");

    let (lock, cv) = &*gate;
    *lock.lock().unwrap() = true;
    cv.notify_all();
    assert!(wait_until(
        || {
            outputs
                .lock()
                .unwrap()
                .iter()
                .any(|line| line.contains("lines omitted"))
        },
        Duration::from_secs(2),
    ));
    let outputs = outputs.lock().unwrap();
    let first_line = outputs
        .iter()
        .find(|line| line.starts_with("line "))
        .expect("at least one real output line");
    assert_eq!(first_line, "line 0\n");
    let omitted_index = outputs
        .iter()
        .position(|line| line.contains("lines omitted"))
        .unwrap();
    let last_line_index = outputs
        .iter()
        .rposition(|line| line.starts_with("line "))
        .unwrap();
    assert!(
        omitted_index < last_line_index,
        "omission marker should precede retained later lines: {outputs:?}"
    );
    assert!(
        outputs.len() <= MAX_QUEUED_OUTPUT_EVENTS + 2,
        "queued output must stay bounded, got {}",
        outputs.len()
    );
    assert!(
        outputs
            .iter()
            .any(|line| line.trim() == format!("line {}\n", flood_lines - 1).trim())
    );
}

#[test]
fn dap_eof_fails_pending_request_with_closed() {
    let (client_reader, server_writer) = io::pipe().expect("pipe");
    let (mut server_reader, client_writer) = io::pipe().expect("pipe");
    let client = DapClient::from_streams(client_reader, client_writer);
    let server = thread::spawn(move || {
        let _request = read_frame(&mut server_reader).expect("initialize request");
        drop(server_writer);
    });
    let error = client
        .request_with_timeout("initialize", Some(json!({})), Duration::from_secs(3))
        .expect_err("server EOF should fail pending request");
    assert!(
        matches!(error, DapError::Closed),
        "unexpected error: {error}"
    );
    server.join().expect("server join");
}

#[test]
fn dap_correlates_out_of_order_responses_times_out_and_cancels_on_close() {
    let (client_reader, mut server_writer) = io::pipe().expect("pipe");
    let (mut server_reader, client_writer) = io::pipe().expect("pipe");
    let client = Arc::new(DapClient::from_streams(client_reader, client_writer));

    let server = thread::spawn(move || {
        let first = read_frame(&mut server_reader).expect("first request");
        let second = read_frame(&mut server_reader).expect("second request");
        assert_eq!(first["command"], "ping");
        assert_eq!(second["command"], "ping");
        // Respond to the second request before the first.
        write_frame(
            &mut server_writer,
            &mock_response(&second, json!({"which": second["arguments"]["which"]})),
            "\r\n\r\n",
        )
        .unwrap();
        write_frame(
            &mut server_writer,
            &mock_response(&first, json!({"which": first["arguments"]["which"]})),
            "\r\n\r\n",
        )
        .unwrap();

        let slow = read_frame(&mut server_reader).expect("slow request");
        assert_eq!(slow["command"], "slow");
        // Deliberately ignore `slow` so the client times out.

        let after = read_frame(&mut server_reader).expect("after request");
        assert_eq!(after["command"], "after");
        write_frame(
            &mut server_writer,
            &mock_response(&after, json!({"which": 3})),
            "\r\n\r\n",
        )
        .unwrap();

        let hang = read_frame(&mut server_reader).expect("hang request");
        assert_eq!(hang["command"], "hang");
        // Wait for client close (EOF on stdin pipe).
        while read_frame(&mut server_reader).is_some() {}
    });

    let c1 = client.clone();
    let c2 = client.clone();
    let t1 = thread::spawn(move || c1.request("ping", Some(json!({"which": 1}))));
    let t2 = thread::spawn(move || c2.request("ping", Some(json!({"which": 2}))));
    let r1 = t1.join().unwrap().expect("first response");
    let r2 = t2.join().unwrap().expect("second response");
    assert_eq!(r1["which"], 1);
    assert_eq!(r2["which"], 2);

    let error = client
        .request_with_timeout(
            "slow",
            Some(json!({"which": 99})),
            Duration::from_millis(60),
        )
        .expect_err("slow request should time out");
    assert!(
        matches!(error, DapError::Timeout { ref command, .. } if command == "slow"),
        "unexpected error: {error}"
    );
    let after = client
        .request("after", Some(json!({"which": 3})))
        .expect("after");
    assert_eq!(after["which"], 3);

    let hanging = {
        let client = client.clone();
        thread::spawn(move || client.request_with_timeout("hang", None, Duration::from_secs(5)))
    };
    thread::sleep(Duration::from_millis(80));
    client.close();
    let cancelled = hanging
        .join()
        .unwrap()
        .expect_err("hang should be cancelled");
    assert!(
        matches!(cancelled, DapError::Closed),
        "unexpected: {cancelled}"
    );
    drop(client);
    server.join().expect("server join");
}

#[test]
fn dap_events_typed_raw_payloads_and_reverse_requests() {
    let (client_reader, mut server_writer) = io::pipe().expect("pipe");
    let (mut server_reader, client_writer) = io::pipe().expect("pipe");
    let client = DapClient::from_streams(client_reader, client_writer);
    let events = Arc::new(Mutex::new(Vec::<DapEvent>::new()));
    let raw_events = Arc::new(Mutex::new(Vec::<(String, Value)>::new()));
    let events_cb = events.clone();
    client.on_event(move |event| events_cb.lock().unwrap().push(event));
    let raw_cb = raw_events.clone();
    client.on_raw_event(move |name, body| {
        raw_cb
            .lock()
            .unwrap()
            .push((name.to_string(), body.clone()));
    });
    let reverse_called = Arc::new(AtomicBool::new(false));
    let reverse_flag = reverse_called.clone();
    client.register_reverse_request_handler("customReverse", move |arguments| {
        reverse_flag.store(true, Ordering::SeqCst);
        Ok(json!({"ok": true, "echo": arguments.get("x").cloned().unwrap_or(Value::Null)}))
    });

    let server = thread::spawn(move || {
        let init = read_frame(&mut server_reader).expect("initialize");
        let event = |seq: i64, name: &str, body: Value| json!({"seq": seq, "type": "event", "event": name, "body": body});
        let messages = vec![
            event(1, "initialized", json!({})),
            event(
                2,
                "stopped",
                json!({"reason": "breakpoint", "threadId": 7, "allThreadsStopped": true, "hitBreakpointIds": [3]}),
            ),
            event(
                3,
                "continued",
                json!({"threadId": 7, "allThreadsContinued": true}),
            ),
            event(4, "exited", json!({"exitCode": 0})),
            event(5, "terminated", json!({})),
            event(6, "thread", json!({"reason": "started", "threadId": 7})),
            event(
                7,
                "output",
                json!({"category": "stdout", "output": "hello\n"}),
            ),
            event(
                8,
                "breakpoint",
                json!({"reason": "changed", "breakpoint": {"id": 3, "verified": true, "line": 12, "source": {"path": "/tmp/Program.cs"}}}),
            ),
            event(
                9,
                "module",
                json!({"reason": "new", "module": {"id": "m1", "name": "app.dll", "path": "/tmp/app.dll", "symbolStatus": "Symbols loaded."}}),
            ),
            event(
                10,
                "process",
                json!({"name": "app", "systemProcessId": 4242, "startMethod": "launch"}),
            ),
            event(11, "customThing", json!({"payload": 99})),
        ];
        for message in messages {
            write_frame(&mut server_writer, &message, "\r\n\r\n").unwrap();
        }
        // Reverse request with a registered handler.
        write_frame(
            &mut server_writer,
            &json!({"seq": 500, "type": "request", "command": "customReverse", "arguments": {"x": 42}}),
            "\r\n\r\n",
        )
        .unwrap();
        let response = read_frame(&mut server_reader).expect("reverse response");
        assert_eq!(response["type"], "response");
        assert_eq!(response["request_seq"], 500);
        assert_eq!(response["success"], true);
        assert_eq!(response["body"]["echo"], 42);
        // Reverse request without a handler.
        write_frame(
            &mut server_writer,
            &json!({"seq": 501, "type": "request", "command": "unsupportedReverse", "arguments": {}}),
            "\r\n\r\n",
        )
        .unwrap();
        let unsupported = read_frame(&mut server_reader).expect("unsupported response");
        assert_eq!(unsupported["request_seq"], 501);
        assert_eq!(unsupported["success"], false);
        assert!(
            unsupported["message"]
                .as_str()
                .unwrap_or("")
                .contains("Unsupported")
        );
        write_frame(
            &mut server_writer,
            &mock_response(
                &init,
                json!({"capabilities": {"supportsConfigurationDoneRequest": true}}),
            ),
            "\r\n\r\n",
        )
        .unwrap();
        // Handle shutdown disconnect and then exit on EOF.
        if let Some(disconnect) = read_frame(&mut server_reader) {
            assert_eq!(disconnect["command"], "disconnect");
            write_frame(
                &mut server_writer,
                &mock_response(&disconnect, json!({})),
                "\r\n\r\n",
            )
            .unwrap();
        }
        while read_frame(&mut server_reader).is_some() {}
    });

    let caps = client.initialize("coreclr").expect("initialize");
    assert!(caps.supports_configuration_done);
    assert!(wait_until(
        || events.lock().unwrap().len() >= 11,
        Duration::from_secs(3)
    ));
    let captured = events.lock().unwrap().clone();
    assert!(matches!(captured[0], DapEvent::Initialized));
    match &captured[1] {
        DapEvent::Stopped(stopped) => {
            assert_eq!(stopped.reason, "breakpoint");
            assert_eq!(stopped.thread_id, Some(7));
            assert_eq!(stopped.all_threads_stopped, Some(true));
            assert_eq!(stopped.hit_breakpoint_ids, vec![3]);
        }
        other => panic!("unexpected event: {other:?}"),
    }
    assert!(matches!(&captured[2], DapEvent::Continued(c) if c.thread_id == Some(7)));
    assert!(matches!(&captured[3], DapEvent::Exited(e) if e.exit_code == Some(0)));
    assert!(matches!(captured[4], DapEvent::Terminated));
    assert!(
        matches!(&captured[5], DapEvent::Thread(t) if t.reason == "started" && t.thread_id == Some(7))
    );
    assert!(
        matches!(&captured[6], DapEvent::Output(o) if o.output == "hello\n" && o.category.as_deref() == Some("stdout"))
    );
    match &captured[7] {
        DapEvent::Breakpoint(bp) => {
            assert_eq!(bp.reason, "changed");
            let bp = bp.breakpoint.as_ref().expect("breakpoint");
            assert!(bp.verified);
            assert_eq!(bp.line, Some(12));
            assert_eq!(bp.source_path.as_deref(), Some("/tmp/Program.cs"));
        }
        other => panic!("unexpected event: {other:?}"),
    }
    match &captured[8] {
        DapEvent::Module(module) => {
            let module = module.module.as_ref().expect("module");
            assert_eq!(module.name, "app.dll");
            assert_eq!(module.symbol_status.as_deref(), Some("Symbols loaded."));
        }
        other => panic!("unexpected event: {other:?}"),
    }
    match &captured[9] {
        DapEvent::Process(process) => {
            assert_eq!(process.name, "app");
            assert_eq!(process.pid, Some(4242));
        }
        other => panic!("unexpected event: {other:?}"),
    }
    match &captured[10] {
        DapEvent::Raw { event, body } => {
            assert_eq!(event, "customThing");
            assert_eq!(body["payload"], 99);
        }
        other => panic!("unexpected event: {other:?}"),
    }
    assert!(reverse_called.load(Ordering::SeqCst));
    let raw = raw_events.lock().unwrap().clone();
    assert_eq!(raw.len(), 11);
    assert_eq!(raw[10].0, "customThing");
    assert_eq!(raw[10].1["payload"], 99);
    client.shutdown(false);
    server.join().expect("server join");
}

#[test]
fn dap_typed_helpers_send_and_parse_expected_payloads() {
    let (client_reader, mut server_writer) = io::pipe().expect("pipe");
    let (mut server_reader, client_writer) = io::pipe().expect("pipe");
    let client = DapClient::from_streams(client_reader, client_writer);
    let recorded = Arc::new(Mutex::new(Vec::<Value>::new()));
    let recorded_server = recorded.clone();

    let server = thread::spawn(move || {
        while let Some(request) = read_frame(&mut server_reader) {
            recorded_server.lock().unwrap().push(request.clone());
            let command = request["command"].as_str().unwrap_or("");
            let body = match command {
                "initialize" => json!({
                    "capabilities": {
                        "supportsConfigurationDoneRequest": true,
                        "supportsFunctionBreakpoints": true,
                        "supportsConditionalBreakpoints": true,
                        "supportsExceptionInfoRequest": true,
                        "supportsExceptionFilterOptions": true,
                        "supportsSetVariable": true,
                        "supportsEvaluateForHovers": true,
                        "supportsTerminateRequest": true,
                        "supportTerminateDebuggee": true,
                        "exceptionBreakpointFilters": [
                            {"filter": "user-unhandled", "label": "user-unhandled", "default": true},
                            {"filter": "all", "label": "all"}
                        ]
                    }
                }),
                "setBreakpoints" => {
                    let items = request["arguments"]["breakpoints"]
                        .as_array()
                        .cloned()
                        .unwrap_or_default();
                    let bps: Vec<Value> = items
                        .iter()
                        .enumerate()
                        .map(|(index, item)| {
                            let line = item["line"].as_u64().unwrap_or(1) as u32;
                            json!({
                                "id": index as i64 + 1,
                                "verified": true,
                                "line": line + 1,
                                "message": "relocated"
                            })
                        })
                        .collect();
                    json!({"breakpoints": bps})
                }
                "setFunctionBreakpoints" => json!({
                    "breakpoints": [{
                        "id": 9,
                        "verified": true,
                        "line": 42,
                        "source": {"path": "/tmp/Foo.cs", "name": "Foo.cs"}
                    }]
                }),
                "continue" => json!({"allThreadsContinued": true}),
                "threads" => {
                    json!({"threads": [{"id": 7, "name": "Main"}, {"id": 8, "name": "Worker"}]})
                }
                "stackTrace" => json!({
                    "stackFrames": [{
                        "id": 100,
                        "name": "Main()",
                        "line": 12,
                        "column": 3,
                        "source": {"path": "/tmp/A.cs", "name": "A.cs"},
                        "moduleId": "m1",
                        "presentationHint": "normal"
                    }]
                }),
                "scopes" => {
                    json!({"scopes": [{"name": "Locals", "variablesReference": 1000, "expensive": false, "namedVariables": 2}]})
                }
                "variables" => {
                    json!({"variables": [{"name": "x", "value": "42", "type": "int", "variablesReference": 0}]})
                }
                "setVariable" => json!({"value": "99", "type": "int", "variablesReference": 0}),
                "evaluate" => json!({"result": "3", "type": "int", "variablesReference": 0}),
                "exceptionInfo" => {
                    json!({"exceptionId": "System.Exception", "description": "boom", "breakMode": "always", "details": {"message": "m"}})
                }
                _ => json!({}),
            };
            write_frame(
                &mut server_writer,
                &mock_response(&request, body),
                "\r\n\r\n",
            )
            .unwrap();
            if command == "disconnect" {
                break;
            }
        }
    });

    let caps = client.initialize("coreclr").expect("initialize caps");
    assert!(caps.supports_configuration_done);
    assert!(caps.supports_function_breakpoints);
    assert!(caps.supports_conditional_breakpoints);
    assert!(caps.supports_exception_info);
    assert!(caps.supports_exception_filter_options);
    assert!(caps.supports_set_variable);
    assert!(caps.supports_evaluate_for_hovers);
    assert!(caps.supports_terminate_request);
    assert!(caps.supports_terminate_debuggee);
    assert_eq!(caps.exception_breakpoint_filters.len(), 2);
    assert_eq!(
        caps.exception_breakpoint_filters[0].filter,
        "user-unhandled"
    );
    assert!(caps.exception_breakpoint_filters[0].default);

    client
        .launch(json!({"program": "/tmp/app.dll", "justMyCode": true}))
        .expect("launch");
    client.attach(json!({"processId": 123})).expect("attach");
    client.configuration_done().expect("configurationDone");

    let bps = client
        .set_breakpoints(
            "/tmp/Program.cs",
            &[DapSourceBreakpoint {
                line: 10,
                column: None,
                condition: Some("i > 2".to_string()),
                hit_condition: Some("==3".to_string()),
                log_message: None,
            }],
        )
        .expect("setBreakpoints");
    assert_eq!(bps.len(), 1);
    assert!(bps[0].verified);
    assert_eq!(bps[0].line, Some(11));
    assert_eq!(bps[0].message.as_deref(), Some("relocated"));

    let fn_bps = client
        .set_function_breakpoints(&[DapFunctionBreakpoint {
            name: "Namespace.Type.Method".to_string(),
            condition: Some("i == 1".to_string()),
            hit_condition: None,
        }])
        .expect("setFunctionBreakpoints");
    assert_eq!(fn_bps.len(), 1);
    assert_eq!(fn_bps[0].line, Some(42));
    assert_eq!(fn_bps[0].source_path.as_deref(), Some("/tmp/Foo.cs"));

    client
        .set_exception_breakpoints(
            &["user-unhandled".to_string()],
            &[DapExceptionFilterOption {
                filter_id: "all".to_string(),
                condition: Some("System.NullReferenceException".to_string()),
            }],
        )
        .expect("setExceptionBreakpoints");

    let cont = client.continue_execution(7).expect("continue");
    assert!(cont.all_threads_continued);
    client.pause(7).expect("pause");
    client.next(7).expect("next");
    client.step_in(7).expect("stepIn");
    client.step_out(7).expect("stepOut");

    let threads = client.threads().expect("threads");
    assert_eq!(threads.len(), 2);
    assert_eq!(threads[0].id, 7);
    assert_eq!(threads[1].name, "Worker");

    let frames = client.stack_trace(7, Some(0), Some(1)).expect("stackTrace");
    assert_eq!(frames.len(), 1);
    assert_eq!(frames[0].id, 100);
    assert_eq!(frames[0].name, "Main()");
    assert_eq!(frames[0].line, Some(12));
    assert_eq!(frames[0].column, Some(3));
    assert_eq!(frames[0].source_path.as_deref(), Some("/tmp/A.cs"));
    assert_eq!(frames[0].module_id.as_deref(), Some("m1"));

    let scopes = client.scopes(100).expect("scopes");
    assert_eq!(scopes.len(), 1);
    assert_eq!(scopes[0].name, "Locals");
    assert_eq!(scopes[0].variables_reference, 1000);

    let vars = client
        .variables(1000, Some(0), Some(10))
        .expect("variables");
    assert_eq!(vars.len(), 1);
    assert_eq!(vars[0].name, "x");
    assert_eq!(vars[0].value, "42");

    let set = client.set_variable(1000, "x", "99").expect("setVariable");
    assert_eq!(set.value, "99");
    assert_eq!(set.type_name.as_deref(), Some("int"));

    let eval = client
        .evaluate("x + 1", Some(100), Some("watch"))
        .expect("evaluate");
    assert_eq!(eval.result, "3");
    assert_eq!(eval.type_name.as_deref(), Some("int"));

    let info = client
        .exception_info(7)
        .expect("exceptionInfo")
        .expect("info");
    assert_eq!(info.exception_id, "System.Exception");
    assert_eq!(info.description.as_deref(), Some("boom"));
    assert_eq!(info.break_mode.as_deref(), Some("always"));

    client.disconnect(true, true).expect("disconnect");
    server.join().expect("server join");

    let requests = recorded.lock().unwrap().clone();
    let commands: Vec<&str> = requests
        .iter()
        .filter_map(|request| request["command"].as_str())
        .collect();
    assert_eq!(
        commands,
        vec![
            "initialize",
            "launch",
            "attach",
            "configurationDone",
            "setBreakpoints",
            "setFunctionBreakpoints",
            "setExceptionBreakpoints",
            "continue",
            "pause",
            "next",
            "stepIn",
            "stepOut",
            "threads",
            "stackTrace",
            "scopes",
            "variables",
            "setVariable",
            "evaluate",
            "exceptionInfo",
            "disconnect",
        ]
    );
    let find = |command: &str| -> &Value {
        requests
            .iter()
            .find(|request| request["command"] == command)
            .unwrap()
    };
    assert_eq!(find("initialize")["arguments"]["adapterID"], "coreclr");
    assert_eq!(find("launch")["arguments"]["program"], "/tmp/app.dll");
    assert_eq!(find("attach")["arguments"]["processId"], 123);
    let set_bp = find("setBreakpoints");
    assert_eq!(set_bp["arguments"]["source"]["path"], "/tmp/Program.cs");
    assert_eq!(set_bp["arguments"]["breakpoints"][0]["line"], 10);
    assert_eq!(set_bp["arguments"]["breakpoints"][0]["condition"], "i > 2");
    assert_eq!(set_bp["arguments"]["breakpoints"][0]["hitCondition"], "==3");
    let set_fn = find("setFunctionBreakpoints");
    assert_eq!(
        set_fn["arguments"]["breakpoints"][0]["name"],
        "Namespace.Type.Method"
    );
    assert_eq!(set_fn["arguments"]["breakpoints"][0]["condition"], "i == 1");
    let set_exc = find("setExceptionBreakpoints");
    assert_eq!(set_exc["arguments"]["filters"][0], "user-unhandled");
    assert_eq!(set_exc["arguments"]["filterOptions"][0]["filterId"], "all");
    assert_eq!(
        set_exc["arguments"]["filterOptions"][0]["condition"],
        "System.NullReferenceException"
    );
    assert_eq!(find("stackTrace")["arguments"]["threadId"], 7);
    assert_eq!(find("variables")["arguments"]["variablesReference"], 1000);
    assert_eq!(find("setVariable")["arguments"]["name"], "x");
    assert_eq!(find("evaluate")["arguments"]["context"], "watch");
    assert_eq!(find("disconnect")["arguments"]["terminateDebuggee"], true);
    assert_eq!(find("disconnect")["arguments"]["restart"], true);
}

#[test]
fn dap_evaluate_serializes_zero_frame_and_omits_absent_frame_id() {
    let (client, endpoint) = MockEndpoint::spawn(|request, responder| {
        responder.respond(
            request,
            json!({"result": "1", "type": "int", "variablesReference": 0}),
        );
    });
    client
        .evaluate("zero", Some(0), Some("watch"))
        .expect("evaluate zero");
    client
        .evaluate("positive", Some(42), Some("watch"))
        .expect("evaluate positive");
    client
        .evaluate("absent", None, Some("repl"))
        .expect("evaluate absent");
    assert!(wait_until(
        || endpoint.requests_of("evaluate").len() == 3,
        Duration::from_secs(2)
    ));
    let requests = endpoint.requests_of("evaluate");
    assert_eq!(requests[0]["arguments"]["frameId"], 0);
    assert_eq!(requests[1]["arguments"]["frameId"], 42);
    assert!(requests[2]["arguments"].get("frameId").is_none());
}

#[test]
fn dap_stream_shutdown_sends_disconnect_flag_and_closes() {
    for terminate_debuggee in [false, true] {
        let (client_reader, mut server_writer) = io::pipe().expect("pipe");
        let (mut server_reader, client_writer) = io::pipe().expect("pipe");
        let client = DapClient::from_streams(client_reader, client_writer);
        let seen = Arc::new(Mutex::new(None::<Value>));
        let seen_server = seen.clone();
        let server = thread::spawn(move || {
            let init = read_frame(&mut server_reader).expect("initialize");
            write_frame(
                &mut server_writer,
                &mock_response(&init, json!({"capabilities": {}})),
                "\r\n\r\n",
            )
            .unwrap();
            if let Some(disconnect) = read_frame(&mut server_reader) {
                *seen_server.lock().unwrap() = Some(disconnect.clone());
                write_frame(
                    &mut server_writer,
                    &mock_response(&disconnect, json!({})),
                    "\r\n\r\n",
                )
                .unwrap();
            }
            while read_frame(&mut server_reader).is_some() {}
        });
        client.initialize("coreclr").expect("initialize");
        let started = Instant::now();
        client.shutdown(terminate_debuggee);
        assert!(started.elapsed() < Duration::from_secs(3));
        server.join().expect("server join");
        let disconnect = seen.lock().unwrap().clone().expect("disconnect seen");
        assert_eq!(disconnect["command"], "disconnect");
        assert_eq!(
            disconnect["arguments"]["terminateDebuggee"],
            terminate_debuggee
        );
    }
}

#[test]
fn dap_spawned_shutdown_kills_process_group_only_when_terminating() {
    let temp = TempDir::new("spawn");
    let child_pid_file = temp.path().join("child.pid");
    let script = write_script(
        temp.path(),
        "adapter.sh",
        &format!("sleep 30 & echo $! > '{}'; wait", child_pid_file.display()),
    );
    let client = DapClient::spawn(&script, &[], None).expect("spawn adapter");
    let adapter_pid = client.adapter_pid().expect("adapter pid") as i32;
    assert!(pid_alive(adapter_pid));
    let child_pid = wait_for_pid_file(&child_pid_file).expect("child pid");
    assert!(pid_alive(child_pid));
    let started = Instant::now();
    client.shutdown(true);
    assert!(started.elapsed() < Duration::from_secs(4));
    assert!(wait_until(
        || !pid_alive(adapter_pid),
        Duration::from_secs(2)
    ));
    assert!(
        wait_until(|| !pid_alive(child_pid), Duration::from_secs(2)),
        "child process {child_pid} should be killed with the launched group"
    );

    // Detach/attached shutdown must never kill an external target process.
    let mut target = Command::new("sleep")
        .arg("30")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("spawn target");
    let hanging = write_script(temp.path(), "hanging.sh", "trap '' TERM; sleep 30");
    let attached_client = DapClient::spawn(&hanging, &[], None).expect("spawn hanging adapter");
    let hanging_pid = attached_client.adapter_pid().unwrap() as i32;
    attached_client.shutdown(false);
    assert!(wait_until(
        || !pid_alive(hanging_pid),
        Duration::from_secs(2)
    ));
    assert!(
        pid_alive(target.id() as i32),
        "attached target must stay alive"
    );
    let _ = target.kill();
    let _ = target.wait();
}

fn wait_for_pid_file(path: &std::path::Path) -> Option<i32> {
    wait_until(|| path.is_file(), Duration::from_secs(2));
    std::fs::read_to_string(path)
        .ok()
        .and_then(|text| text.trim().parse::<i32>().ok())
}

// ---------------------------------------------------------------------------
// Local process discovery tests (#117)
// ---------------------------------------------------------------------------

#[test]
fn processes_parse_macos_ps_output_handles_truncated_comm_and_spaces() {
    let output = concat!(
        "    1 root             /sbin/launchd    /sbin/launchd\n",
        "  134 islam            /System/Library/ /System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU\n",
        "  744 islam            /Applications/Co /Applications/Command X.app/Contents/MacOS/Command X\n",
        "29249 islam            dotnet           dotnet --roll-forward LatestMajor /tmp/BuildHost.dll abc\n",
        "  338 _corespeechd     /System/Library/ /System/Library/PrivateFrameworks/CoreSpeech.framework/corespeechd_system\n",
        "  900 islam /Applications/My App.app/Contents/MacOS/My App /Applications/My App.app/Contents/MacOS/My App --flag value\n",
        "  901 islam bash bash -l\n",
        "\n",
        "bad line without pid\n",
    );
    let parsed = parse_ps_output(output);
    assert_eq!(parsed.len(), 7);
    let by_pid = |pid: u32| parsed.iter().find(|process| process.pid == pid).unwrap();

    let launchd = by_pid(1);
    assert_eq!(launchd.user, "root");
    assert_eq!(launchd.comm, "/sbin/launchd");
    assert_eq!(launchd.args, "/sbin/launchd");

    let webkit = by_pid(134);
    assert_eq!(webkit.comm, "/System/Library/");
    assert!(
        webkit
            .args
            .starts_with("/System/Library/Frameworks/WebKit.framework/")
    );

    let command_x = by_pid(744);
    assert_eq!(command_x.comm, "/Applications/Co");
    assert_eq!(
        command_x.args,
        "/Applications/Command X.app/Contents/MacOS/Command X"
    );

    let dotnet = by_pid(29249);
    assert_eq!(dotnet.comm, "dotnet");
    assert!(dotnet.args.starts_with("dotnet --roll-forward"));
    assert!(dotnet.args.contains("/tmp/BuildHost.dll abc"));

    let speech = by_pid(338);
    assert_eq!(speech.user, "_corespeechd");
    assert_eq!(speech.comm, "/System/Library/");
    assert!(speech.args.contains("corespeechd_system"));

    let spaced = by_pid(900);
    assert_eq!(
        spaced.comm,
        "/Applications/My App.app/Contents/MacOS/My App"
    );
    assert_eq!(
        spaced.args,
        "/Applications/My App.app/Contents/MacOS/My App --flag value"
    );

    let bash = by_pid(901);
    assert_eq!(bash.comm, "bash");
    assert_eq!(bash.args, "bash -l");
}

#[test]
fn processes_detect_dotnet_sockets_heuristics_filters_and_sorting() {
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    // Unix socket paths are limited to 104 bytes on macOS.
    let temp_path = PathBuf::from("/tmp").join(format!(
        "m964-{}-{}",
        std::process::id(),
        nanos % 1_000_000_000
    ));
    let dir_one = temp_path.join("a");
    let dir_two = temp_path.join("b");
    std::fs::create_dir_all(&dir_one).unwrap();
    std::fs::create_dir_all(&dir_two).unwrap();

    let current_pid = std::process::id();
    let live_socket = dir_one.join(format!("dotnet-diagnostic-{current_pid}-12345-socket"));
    let stale_socket = dir_one.join(format!("dotnet-diagnostic-{current_pid}-0000000000-socket"));
    drop(UnixListener::bind(&stale_socket).unwrap());
    let _live_listener = UnixListener::bind(&live_socket).unwrap();

    let mut stale_child = Command::new("sleep")
        .arg("30")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    let child_pid = stale_child.id();
    let child_stale_socket = dir_two.join(format!("dotnet-diagnostic-{child_pid}-999-socket"));
    drop(UnixListener::bind(&child_stale_socket).unwrap());
    assert!(child_stale_socket.exists());

    std::fs::write(dir_one.join("dotnet-diagnostic-450-1-socket"), b"").unwrap();
    std::fs::write(dir_one.join("dotnet-diagnostic-bad-123-socket"), b"").unwrap();
    std::fs::write(dir_one.join("unrelated-diagnostic-400-1-socket"), b"").unwrap();

    let sockets = diagnostic_socket_map_in(&[dir_one.clone(), dir_two.clone()]);
    assert_eq!(sockets.len(), 1);
    assert_eq!(sockets.get(&current_pid), Some(&live_socket));
    assert!(!sockets.contains_key(&child_pid));

    let ps_output = format!(
        "  {current_pid} islam            myapp           /opt/my app/myapp --serve\n  400 islam            worker          /usr/bin/worker --serve\n  450 islam            worker          /usr/bin/worker2 --serve\n  500 islam            dotnet          dotnet /tmp/Tool.dll\n  600 islam            zsh             /bin/zsh -c sleep 300; echo App.dll\n  {child_pid} islam            sleep           sleep 30\n"
    );
    let parsed = parse_ps_output(&ps_output);
    assert_eq!(parsed.len(), 6);
    let processes = build_process_infos(&parsed, &sockets, &|process| match process.pid {
        pid if pid == current_pid => ("myapp".to_string(), "arm64".to_string()),
        400 | 450 => ("worker".to_string(), "arm64".to_string()),
        500 => ("tool".to_string(), "x86_64".to_string()),
        600 => ("zsh".to_string(), "arm64".to_string()),
        _ => ("sleep".to_string(), "arm64".to_string()),
    });
    let by_pid = |pid: u32| processes.iter().find(|process| process.pid == pid).unwrap();

    let app = by_pid(current_pid);
    assert!(
        app.is_dotnet,
        "live diagnostic socket must badge .NET even for apphosts"
    );
    assert_eq!(
        app.diagnostic_socket_path.as_deref(),
        Some(live_socket.to_string_lossy().as_ref()),
        "the stale candidate sorts first but the live socket must be chosen"
    );
    assert_eq!(app.architecture, "arm64");
    assert_eq!(app.command_line, "/opt/my app/myapp --serve");
    assert_eq!(app.name, "myapp");

    let worker = by_pid(400);
    assert!(!worker.is_dotnet);
    assert!(worker.diagnostic_socket_path.is_none());

    let regular = by_pid(450);
    assert!(!regular.is_dotnet);
    assert!(regular.diagnostic_socket_path.is_none());

    let reused = by_pid(child_pid);
    assert!(
        !reused.is_dotnet,
        "a leftover socket matching a reused PID must not badge .NET"
    );
    assert!(reused.diagnostic_socket_path.is_none());

    let tool = by_pid(500);
    assert!(
        tool.is_dotnet,
        ".dll host heuristic should badge managed app"
    );
    assert!(
        !by_pid(600).is_dotnet,
        "a .dll mentioned in a shell's command line is not a .NET process"
    );
    assert!(tool.diagnostic_socket_path.is_none());

    let _ = stale_child.kill();
    let _ = stale_child.wait();

    let dotnet_only = filter_processes(processes.clone(), true, "", ProcessSort::Pid);
    let mut expected_dotnet = vec![current_pid, 500];
    expected_dotnet.sort();
    assert_eq!(
        dotnet_only
            .iter()
            .map(|process| process.pid)
            .collect::<Vec<_>>(),
        expected_dotnet
    );
    let searched = filter_processes(processes.clone(), false, "MY APP", ProcessSort::Pid);
    assert_eq!(searched.len(), 1);
    assert_eq!(searched[0].pid, current_pid);
    let by_number = filter_processes(
        processes.clone(),
        false,
        &current_pid.to_string(),
        ProcessSort::Pid,
    );
    assert_eq!(by_number.len(), 1);
    assert_eq!(by_number[0].pid, current_pid);
    let by_name = filter_processes(processes.clone(), false, "", ProcessSort::Name);
    let names: Vec<&str> = by_name
        .iter()
        .map(|process| process.name.as_str())
        .collect();
    let mut sorted_names = names.clone();
    sorted_names.sort();
    assert_eq!(names, sorted_names);
    let dotnet_first = filter_processes(processes, false, "", ProcessSort::DotnetFirst);
    let first_non_dotnet = dotnet_first
        .iter()
        .position(|process| !process.is_dotnet)
        .unwrap();
    assert!(
        dotnet_first[..first_non_dotnet]
            .iter()
            .all(|process| process.is_dotnet)
    );
    assert!(
        dotnet_first[first_non_dotnet..]
            .iter()
            .all(|process| !process.is_dotnet)
    );
    let _ = std::fs::remove_dir_all(&temp_path);
}

#[test]
fn processes_detect_macho_architecture_and_cache_per_path() {
    let arm64 = [
        0xcfu8, 0xfa, 0xed, 0xfe, 0x0c, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0, 0, 0,
    ];
    let x86_64 = [
        0xcfu8, 0xfa, 0xed, 0xfe, 0x07, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0, 0, 0,
    ];
    assert_eq!(parse_macho_architecture(&arm64), Some("arm64"));
    assert_eq!(parse_macho_architecture(&x86_64), Some("x86_64"));
    assert_eq!(parse_macho_architecture(b"not a mach-o binary"), None);

    // FAT_MAGIC big-endian header with x86_64 then arm64 slices.
    let mut fat = Vec::new();
    fat.extend_from_slice(&[0xca, 0xfe, 0xba, 0xbe]);
    fat.extend_from_slice(&2u32.to_be_bytes());
    for cpu in [0x01000007u32, 0x0100000cu32] {
        fat.extend_from_slice(&cpu.to_be_bytes());
        fat.extend_from_slice(&[0u8; 16]);
    }
    let host = host_architecture();
    assert!(host == "arm64" || host == "x86_64");
    assert_eq!(
        parse_macho_architecture(&fat).as_deref(),
        Some(host.as_str())
    );

    let temp = TempDir::new("macho");
    let binary = temp.path().join("arm-binary");
    std::fs::write(&binary, arm64).unwrap();
    assert_eq!(architecture_for_path(&binary), "arm64");
    // Overwriting does not re-read the path: architecture is cached per path.
    std::fs::write(&binary, x86_64).unwrap();
    assert_eq!(architecture_for_path(&binary), "arm64");

    let other = temp.path().join("x86-binary");
    std::fs::write(&other, x86_64).unwrap();
    assert_eq!(architecture_for_path(&other), "x86_64");
    let text = temp.path().join("script.sh");
    std::fs::write(&text, "#!/bin/sh\n").unwrap();
    assert_eq!(architecture_for_path(&text), host_architecture());
}

#[test]
fn processes_verify_attachable_and_live_listing() {
    let current_pid = std::process::id();
    let info = verify_process_attachable(current_pid).expect("current process attachable");
    assert_eq!(info.pid, current_pid);
    assert!(!info.name.is_empty());
    assert!(!info.command_line.is_empty());
    assert!(!info.architecture.is_empty());

    // A process that just exited yields the actionable "Process exited" error.
    let mut child = Command::new("sleep")
        .arg("30")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("spawn sleep");
    let dead_pid = child.id();
    let _ = child.kill();
    let _ = child.wait();
    let error = verify_process_attachable(dead_pid).expect_err("exited process must fail");
    assert!(
        error.contains("Process exited") || error.to_lowercase().contains("exited"),
        "unexpected error: {error}"
    );
    let error = verify_process_attachable(0).expect_err("pid 0 must fail");
    assert!(error.to_lowercase().contains("invalid") || error.to_lowercase().contains("exited"));

    if unsafe { libc::geteuid() } != 0 {
        let permission_error = verify_process_attachable(1).expect_err("pid 1 is root-owned");
        assert!(
            permission_error.contains("Permission denied"),
            "unexpected error: {permission_error}"
        );
    }

    let listed = list_processes().expect("list processes");
    assert!(!listed.is_empty());
    let me = listed
        .iter()
        .find(|process| process.pid == current_pid)
        .expect("current process listed");
    assert!(!me.command_line.is_empty());
    assert!(!me.architecture.is_empty());

    let filtered = list_processes_filtered(false, &current_pid.to_string(), ProcessSort::Pid)
        .expect("filtered list");
    assert!(filtered.iter().any(|process| process.pid == current_pid));
    let dotnet_only =
        list_processes_filtered(true, "", ProcessSort::DotnetFirst).expect("dotnet filtered list");
    assert!(dotnet_only.iter().all(|process| process.is_dotnet));
    for window in dotnet_only.windows(2) {
        assert!(window[0].is_dotnet);
    }
}

#[test]
fn processes_keep_same_named_processes_distinct_by_pid_and_command_line() {
    let temp = TempDir::new("same-name");
    let ps_output = concat!(
        "  600 islam            worker          /opt/worker --first\n",
        "  601 islam            worker          /opt/worker --second\n",
    );
    let parsed = parse_ps_output(ps_output);
    let sockets = diagnostic_socket_map_in(&[temp.path().to_path_buf()]);
    let processes = build_process_infos(&parsed, &sockets, &|_| {
        ("worker".to_string(), "arm64".to_string())
    });
    assert_eq!(processes.len(), 2);
    assert_eq!(processes[0].pid, 600);
    assert_eq!(processes[1].pid, 601);
    assert_eq!(processes[0].name, processes[1].name);
    assert_ne!(processes[0].command_line, processes[1].command_line);
    let filtered = filter_processes(processes, false, "worker", ProcessSort::Pid);
    assert_eq!(
        filtered
            .iter()
            .map(|process| process.pid)
            .collect::<Vec<_>>(),
        vec![600, 601]
    );
}

// ---------------------------------------------------------------------------
// Session lifecycle mock tests (#116, #117, #122, #126, #822)
// ---------------------------------------------------------------------------

fn mock_caps_json() -> Value {
    json!({
        "supportsConfigurationDoneRequest": true,
        "supportsFunctionBreakpoints": true,
        "supportsConditionalBreakpoints": true,
        "supportsHitConditionalBreakpoints": false,
        "supportsExceptionInfoRequest": true,
        "supportsExceptionFilterOptions": true,
        "supportsSetVariable": true,
        "supportsEvaluateForHovers": true,
        "supportsTerminateRequest": true,
        "supportTerminateDebuggee": true,
        "supportsMinkHotReload": true,
        "exceptionBreakpointFilters": [
            {"filter": "user-unhandled", "label": "user-unhandled"},
            {"filter": "all", "label": "all"}
        ]
    })
}

#[derive(Clone)]
struct MockBehavior {
    caps: Value,
    stack_file: String,
    stack_line: i64,
    stack_frame_id: i64,
    stack_frames: Option<Vec<Value>>,
    empty_stack: bool,
    emit_initialized: bool,
    ignore_launch: bool,
    emit_entry_stop: bool,
    verified_set_breakpoints: bool,
    set_breakpoint_message: Option<String>,
    loop_remaining: Option<u32>,
    active_source_lines: Vec<u64>,
    /// Commands whose response the test sends itself.
    hold: Vec<&'static str>,
    held: Vec<Value>,
}

impl Default for MockBehavior {
    fn default() -> Self {
        Self {
            caps: mock_caps_json(),
            stack_file: "/tmp/Program.cs".to_string(),
            stack_line: 10,
            stack_frame_id: 100,
            stack_frames: None,
            empty_stack: false,
            emit_initialized: true,
            ignore_launch: false,
            emit_entry_stop: false,
            verified_set_breakpoints: true,
            set_breakpoint_message: None,
            loop_remaining: None,
            active_source_lines: Vec::new(),
            hold: Vec::new(),
            held: Vec::new(),
        }
    }
}

#[derive(Clone)]
struct MockResponder {
    writer: Arc<Mutex<Option<io::PipeWriter>>>,
}

impl MockResponder {
    fn send(&self, value: &Value) {
        let mut guard = self.writer.lock().unwrap();
        if let Some(writer) = guard.as_mut() {
            let _ = write_frame(writer, value, "\r\n\r\n");
        }
    }

    fn respond(&self, request: &Value, body: Value) {
        self.send(&mock_response(request, body));
    }

    fn emit(&self, event: &str, body: Value) {
        self.send(&json!({
            "seq": 900000,
            "type": "event",
            "event": event,
            "body": body,
        }));
    }
}

struct MockEndpoint {
    requests: Arc<Mutex<Vec<Value>>>,
    writer: Arc<Mutex<Option<io::PipeWriter>>>,
    thread: Mutex<Option<thread::JoinHandle<()>>>,
}

impl MockEndpoint {
    fn spawn<F>(responder: F) -> (DapClient, Self)
    where
        F: Fn(&Value, &MockResponder) + Send + Sync + 'static,
    {
        let (client_reader, server_writer) = io::pipe().expect("pipe");
        let (mut server_reader, client_writer) = io::pipe().expect("pipe");
        let writer = Arc::new(Mutex::new(Some(server_writer)));
        let requests = Arc::new(Mutex::new(Vec::new()));
        let writer_thread = writer.clone();
        let requests_thread = requests.clone();
        let thread = thread::spawn(move || {
            while let Some(request) = read_frame(&mut server_reader) {
                requests_thread.lock().unwrap().push(request.clone());
                let ctx = MockResponder {
                    writer: writer_thread.clone(),
                };
                responder(&request, &ctx);
            }
            writer_thread.lock().unwrap().take();
        });
        let client = DapClient::from_streams(client_reader, client_writer);
        (
            client,
            Self {
                requests,
                writer,
                thread: Mutex::new(Some(thread)),
            },
        )
    }

    fn emit(&self, event: &str, body: Value) {
        let value = json!({
            "seq": 900001,
            "type": "event",
            "event": event,
            "body": body,
        });
        let mut guard = self.writer.lock().unwrap();
        if let Some(writer) = guard.as_mut() {
            let _ = write_frame(writer, &value, "\r\n\r\n");
        }
    }

    /// Answers a request the mock held back.
    fn release(&self, request: &Value, success: bool) {
        let mut response = mock_response(request, json!({}));
        response["success"] = json!(success);
        if !success {
            response["message"] = json!("rejected by test");
        }
        let mut guard = self.writer.lock().unwrap();
        if let Some(writer) = guard.as_mut() {
            let _ = write_frame(writer, &response, "\r\n\r\n");
        }
    }

    fn requests(&self) -> Vec<Value> {
        self.requests.lock().unwrap().clone()
    }

    fn requests_of(&self, command: &str) -> Vec<Value> {
        self.requests
            .lock()
            .unwrap()
            .iter()
            .filter(|request| request["command"] == command)
            .cloned()
            .collect()
    }

    fn count(&self, command: &str) -> usize {
        self.requests
            .lock()
            .unwrap()
            .iter()
            .filter(|request| request["command"] == command)
            .count()
    }

    fn join(&self) {
        let handle = self.thread.lock().unwrap().take();
        if let Some(handle) = handle {
            let _ = handle.join();
        }
    }
}

fn spawn_mock_bundle() -> (DapClient, MockEndpoint, Arc<Mutex<MockBehavior>>) {
    let behavior = Arc::new(Mutex::new(MockBehavior::default()));
    let behavior_handler = behavior.clone();
    let (client, endpoint) = MockEndpoint::spawn(move |request, responder| {
        let command = request["command"].as_str().unwrap_or("");
        {
            let mut guard = behavior_handler.lock().unwrap();
            if guard.hold.contains(&command) {
                guard.held.push(request.clone());
                return;
            }
        }
        match command {
            "initialize" => {
                let (caps, emit_initialized) = {
                    let guard = behavior_handler.lock().unwrap();
                    (guard.caps.clone(), guard.emit_initialized)
                };
                responder.respond(request, json!({"capabilities": caps}));
                if emit_initialized {
                    responder.emit("initialized", json!({}));
                }
            }
            "launch" => {
                let ignore = behavior_handler.lock().unwrap().ignore_launch;
                if !ignore {
                    responder.respond(request, json!({}));
                }
            }
            "setBreakpoints" => {
                let (verified, message) = {
                    let guard = behavior_handler.lock().unwrap();
                    (
                        guard.verified_set_breakpoints,
                        guard.set_breakpoint_message.clone(),
                    )
                };
                let path = request["arguments"]["source"]["path"]
                    .as_str()
                    .unwrap_or("")
                    .to_string();
                let items = request["arguments"]["breakpoints"]
                    .as_array()
                    .cloned()
                    .unwrap_or_default();
                behavior_handler.lock().unwrap().active_source_lines = items
                    .iter()
                    .filter_map(|item| item["line"].as_u64())
                    .collect();
                let bps: Vec<Value> = items
                    .iter()
                    .enumerate()
                    .map(|(index, item)| {
                        let line = item["line"].as_u64().unwrap_or(1);
                        let mut bp = json!({
                            "id": index as i64 + 1,
                            "verified": verified,
                            "line": line,
                            "source": {"path": path, "name": "Program.cs"},
                        });
                        if let Some(message) = &message {
                            bp["message"] = json!(message);
                        }
                        bp
                    })
                    .collect();
                responder.respond(request, json!({"breakpoints": bps}));
            }
            "setFunctionBreakpoints" => {
                let items = request["arguments"]["breakpoints"]
                    .as_array()
                    .cloned()
                    .unwrap_or_default();
                let bps: Vec<Value> = items
                    .iter()
                    .enumerate()
                    .map(|(index, _)| {
                        json!({
                            "id": index as i64 + 1,
                            "verified": true,
                            "line": 99,
                            "source": {"path": "/tmp/Function.cs", "name": "Function.cs"}
                        })
                    })
                    .collect();
                responder.respond(request, json!({"breakpoints": bps}));
            }
            "configurationDone" => {
                responder.respond(request, json!({}));
                let emit_entry = behavior_handler.lock().unwrap().emit_entry_stop;
                if emit_entry {
                    responder.emit(
                        "stopped",
                        json!({"reason": "entry", "threadId": 1, "allThreadsStopped": true}),
                    );
                }
            }
            "continue" => {
                responder.respond(request, json!({"allThreadsContinued": true}));
                let mut guard = behavior_handler.lock().unwrap();
                if let Some(remaining) = guard.loop_remaining {
                    if remaining > 0
                        && guard
                            .active_source_lines
                            .contains(&(guard.stack_line as u64))
                    {
                        guard.loop_remaining = Some(remaining - 1);
                        responder.emit(
                            "stopped",
                            json!({"reason": "breakpoint", "threadId": 1, "hitBreakpointIds": [1]}),
                        );
                    } else {
                        responder.emit("exited", json!({"exitCode": 0}));
                    }
                }
            }
            "threads" => responder.respond(
                request,
                json!({"threads": [{"id": 1, "name": "Main Thread"}]}),
            ),
            "stackTrace" => {
                let (file, line, frame_id, empty_stack, custom_frames) = {
                    let guard = behavior_handler.lock().unwrap();
                    (
                        guard.stack_file.clone(),
                        guard.stack_line,
                        guard.stack_frame_id,
                        guard.empty_stack,
                        guard.stack_frames.clone(),
                    )
                };
                let stack_frames = if let Some(frames) = custom_frames {
                    frames
                } else if empty_stack {
                    Vec::new()
                } else {
                    vec![json!({
                        "id": frame_id,
                        "name": "Program.Main()",
                        "line": line,
                        "column": 1,
                        "source": {"path": file, "name": "Program.cs"}
                    })]
                };
                responder.respond(request, json!({"stackFrames": stack_frames}));
            }
            "scopes" => responder.respond(request, json!({"scopes": []})),
            "variables" => responder.respond(request, json!({"variables": []})),
            "evaluate" => responder.respond(
                request,
                json!({"result": "0", "type": "int", "variablesReference": 0}),
            ),
            "exceptionInfo" => responder.respond(request, json!({})),
            _ => responder.respond(request, json!({})),
        }
    });
    (client, endpoint, behavior)
}

fn set_launch_queue(manager: &Arc<DebugSessionManager>, clients: Vec<DapClient>) {
    let queue = Arc::new(Mutex::new(clients.into_iter().collect::<VecDeque<_>>()));
    manager.set_launch_launcher(move |_request, _program| {
        queue
            .lock()
            .unwrap()
            .pop_front()
            .ok_or_else(|| "No mock launch client queued.".to_string())
    });
}

fn set_attach_queue(manager: &Arc<DebugSessionManager>, clients: Vec<DapClient>) {
    let queue = Arc::new(Mutex::new(clients.into_iter().collect::<VecDeque<_>>()));
    manager.set_attach_launcher(move |_request, _program| {
        queue
            .lock()
            .unwrap()
            .pop_front()
            .ok_or_else(|| "No mock attach client queued.".to_string())
    });
}

struct EventCapture {
    snapshots: Arc<Mutex<Vec<DebugSessionSnapshot>>>,
    snapshots_changed: Arc<Condvar>,
    breakpoint_events: Arc<Mutex<Vec<BreakpointUpdateEvent>>>,
    subscription_id: u64,
}

impl EventCapture {
    fn new(workspace_path: &str) -> Self {
        let snapshots = Arc::new(Mutex::new(Vec::<DebugSessionSnapshot>::new()));
        let snapshots_changed = Arc::new(Condvar::new());
        let breakpoint_events = Arc::new(Mutex::new(Vec::<BreakpointUpdateEvent>::new()));
        let snapshots_cb = snapshots.clone();
        let snapshots_changed_cb = snapshots_changed.clone();
        let breakpoint_cb = breakpoint_events.clone();
        let workspace = workspace_path.to_string();
        let subscription_id = subscribe(move |event| match event {
            Event::DebugSessionUpdated(snapshot) if snapshot.workspace_path == workspace => {
                snapshots_cb.lock().unwrap().push(snapshot.clone());
                snapshots_changed_cb.notify_all();
            }
            Event::DebugBreakpointsUpdated(update) if update.workspace_path == workspace => {
                breakpoint_cb.lock().unwrap().push(update.clone());
            }
            _ => {}
        });
        Self {
            snapshots,
            snapshots_changed,
            breakpoint_events,
            subscription_id,
        }
    }

    fn snapshots_for(&self, session_id: u64) -> Vec<DebugSessionSnapshot> {
        self.snapshots
            .lock()
            .unwrap()
            .iter()
            .filter(|snapshot| snapshot.session_id == session_id)
            .cloned()
            .collect()
    }

    fn count_stage(&self, session_id: u64, stage: DebugSessionStage) -> usize {
        self.snapshots_for(session_id)
            .iter()
            .filter(|snapshot| snapshot.stage == stage)
            .count()
    }

    fn terminal_count(&self, session_id: u64) -> usize {
        self.snapshots_for(session_id)
            .iter()
            .filter(|snapshot| {
                matches!(
                    snapshot.stage,
                    DebugSessionStage::Exited | DebugSessionStage::Failed
                )
            })
            .count()
    }

    fn assert_one_terminal_event(&self, session_id: u64) {
        // Exited state is visible before the event listener records its snapshot.
        let (snapshots, _) = self
            .snapshots_changed
            .wait_timeout_while(
                self.snapshots.lock().unwrap(),
                Duration::from_secs(3),
                |snapshots| {
                    !snapshots.iter().any(|snapshot| {
                        snapshot.session_id == session_id
                            && matches!(
                                snapshot.stage,
                                DebugSessionStage::Exited | DebugSessionStage::Failed
                            )
                    })
                },
            )
            .unwrap();
        drop(snapshots);
        assert_eq!(self.terminal_count(session_id), 1, "session {session_id}");
    }
}

impl Drop for EventCapture {
    fn drop(&mut self) {
        unsubscribe(self.subscription_id);
    }
}

fn sample_launch_request(workspace: &Path) -> DebugLaunchRequest {
    let project = workspace.join("App.csproj");
    let program = workspace.join("App.dll");
    DebugLaunchRequest {
        project_path: project.to_string_lossy().into_owned(),
        target_path: project.to_string_lossy().into_owned(),
        program_path: program.to_string_lossy().into_owned(),
        working_dir: workspace.to_string_lossy().into_owned(),
        args: vec!["--flag".to_string()],
        env: vec![DebugEnvVar {
            key: "FOO".to_string(),
            value: "bar".to_string(),
        }],
        configuration: "Debug".to_string(),
        framework: Some("net10.0".to_string()),
        profile_name: None,
        stop_at_entry: false,
        just_my_code: true,
        step_over_properties_and_operators: true,
        hot_reload_enabled: false,
        diagnostic_tools_enabled: false,
        bundled_debugger_dir: None,
        bundled_hot_reload_dir: None,
        application_input: false,
        application_url: None,
        launch_browser: false,
        launch_url: None,
    }
}

fn sample_source_spec(path: &Path, line: u32) -> SourceBreakpointSpec {
    SourceBreakpointSpec {
        id: None,
        canonical_path: path.to_string_lossy().into_owned(),
        requested_line: line,
        enabled: true,
        condition: None,
        hit_count_operator: None,
        hit_count_value: None,
    }
}

fn wait_for_session(
    manager: &DebugSessionManager,
    session_id: u64,
    predicate: impl Fn(&DebugSessionSnapshot) -> bool,
    timeout: Duration,
) -> DebugSessionSnapshot {
    let session = manager
        .get_session(session_id)
        .expect("debug session exists");
    session
        .wait_for_snapshot(predicate, timeout)
        .unwrap_or_else(|| panic!("timed out; last snapshot: {:?}", session.snapshot()))
}

fn emit_stopped(
    endpoint: &MockEndpoint,
    behavior: &Arc<Mutex<MockBehavior>>,
    reason: &str,
    line: i64,
) {
    {
        let mut guard = behavior.lock().unwrap();
        guard.stack_line = line;
    }
    endpoint.emit(
        "stopped",
        json!({"reason": reason, "threadId": 1, "allThreadsStopped": true}),
    );
}

fn find_request<'a>(requests: &'a [Value], command: &str) -> &'a Value {
    requests
        .iter()
        .find(|request| request["command"] == command)
        .unwrap_or_else(|| panic!("missing {command} request in {requests:?}"))
}

#[test]
fn session_mock_lifecycle_running_paused_exited_single_terminal() {
    let temp = TempDir::new("session-lifecycle");
    let workspace = temp.path().join("workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    let source_file = workspace.join("Program.cs");
    std::fs::write(&source_file, "class Program {}\n").unwrap();
    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let capture = EventCapture::new(&manager.workspace_path().to_string());
    let (client, endpoint, behavior) = spawn_mock_bundle();
    behavior.lock().unwrap().stack_file = source_file.to_string_lossy().into_owned();
    set_launch_queue(&manager, vec![client]);

    let record = manager.upsert_source_breakpoint(sample_source_spec(&source_file, 10));
    assert_eq!(record.requested_line, Some(10));

    let result = manager.launch_session(sample_launch_request(&workspace));
    assert!(result.started, "launch failed: {}", result.message);
    let session_id = result.session_id.expect("session id");
    let running = wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );
    assert_eq!(running.ownership, DebugSessionOwnership::Launched);
    assert_eq!(running.project_name, "App");
    assert_eq!(running.process_name, "App");
    assert!(!running.hot_reload_supported);
    assert!(running.function_breakpoints_supported);
    assert!(running.exception_filters_supported);
    assert!(running.set_variable_supported);

    let requests = endpoint.requests();
    let launch_args = &find_request(&requests, "launch")["arguments"];
    assert_eq!(
        launch_args["program"],
        workspace.join("App.dll").to_string_lossy().as_ref()
    );
    assert_eq!(launch_args["args"], json!(["--flag"]));
    assert_eq!(launch_args["cwd"], workspace.to_string_lossy().as_ref());
    assert_eq!(launch_args["stopAtEntry"], false);
    assert_eq!(launch_args["justMyCode"], true);
    assert_eq!(launch_args["enableStepFiltering"], true);
    assert_eq!(launch_args["env"]["FOO"], "bar");
    assert_eq!(
        find_request(&requests, "initialize")["arguments"]["adapterID"],
        "coreclr"
    );
    assert!(endpoint.count("configurationDone") == 1);

    // Initial setBreakpoints synced on `initialized` and verified.
    let set_bp = endpoint.requests_of("setBreakpoints");
    assert!(!set_bp.is_empty());
    assert_eq!(
        set_bp[0]["arguments"]["source"]["path"],
        canonicalize_or_normalize(&source_file.to_string_lossy()).as_str()
    );
    assert_eq!(set_bp[0]["arguments"]["breakpoints"][0]["line"], 10);
    let stored = manager
        .list_breakpoints()
        .into_iter()
        .find(|bp| bp.id == record.id)
        .unwrap();
    let binding = manager
        .breakpoint_bindings()
        .into_iter()
        .find(|binding| binding.breakpoint_id == stored.id)
        .unwrap();
    assert_eq!(binding.session_id, session_id);
    assert_eq!(binding.bound_line, Some(10));
    assert_eq!(
        binding.state,
        mink_runtime::debug::model::BreakpointVerificationState::Verified
    );

    // Lifecycle events include Starting then Running.
    let stages: Vec<DebugSessionStage> = capture
        .snapshots_for(session_id)
        .iter()
        .map(|snapshot| snapshot.stage)
        .collect();
    assert!(
        stages.contains(&DebugSessionStage::Starting),
        "stages: {stages:?}"
    );
    assert!(stages.contains(&DebugSessionStage::Running));
    assert_eq!(capture.terminal_count(session_id), 0);
    assert!(
        capture
            .breakpoint_events
            .lock()
            .unwrap()
            .iter()
            .any(|event| event.session_id == Some(session_id))
    );

    endpoint.emit(
        "process",
        json!({"name": "App", "systemProcessId": 4242, "startMethod": "launch"}),
    );
    let with_pid = wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.pid == Some(4242),
        Duration::from_secs(2),
    );
    assert_eq!(with_pid.pid, Some(4242));

    emit_stopped(&endpoint, &behavior, "breakpoint", 10);
    let paused = wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Paused,
        Duration::from_secs(3),
    );
    assert_eq!(paused.stop_reason, Some(DebugStopReason::Breakpoint));
    assert_eq!(paused.stop_generation, 1);
    assert_eq!(paused.active_thread_id, Some(1));
    assert_eq!(paused.active_frame_id, Some(100));
    assert_eq!(
        paused.current_file.as_deref(),
        Some(canonicalize_or_normalize(&source_file.to_string_lossy()).as_str())
    );
    assert_eq!(paused.current_line, Some(10));
    assert_eq!(paused.current_column, Some(1));
    assert!(!paused.has_unseen_background_stop);

    assert!(manager.continue_session(session_id).unwrap());
    let resumed = wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(2),
    );
    assert_eq!(resumed.stop_generation, 2);
    assert_eq!(resumed.current_line, None);
    assert_eq!(resumed.current_file, None);
    assert_eq!(resumed.stop_reason, None);
    assert_eq!(resumed.in_flight_command, None);
    assert_eq!(endpoint.count("continue"), 1);

    endpoint.emit("exited", json!({"exitCode": 0}));
    let exited = wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Exited,
        Duration::from_secs(3),
    );
    assert!(exited.stop_generation >= 3);
    assert_eq!(exited.current_line, None);
    assert!(exited.summary_message.to_lowercase().contains("exit"));
    capture.assert_one_terminal_event(session_id);

    // A duplicate terminated event must not emit a second terminal event.
    endpoint.emit("terminated", json!({}));
    thread::sleep(Duration::from_millis(80));
    assert_eq!(capture.terminal_count(session_id), 1);
    assert_eq!(endpoint.count("disconnect"), 1);
    let disconnect = &endpoint.requests_of("disconnect")[0]["arguments"];
    assert_eq!(disconnect["terminateDebuggee"], true);
    endpoint.join();
}

#[test]
fn session_stop_preserves_zero_frame_and_omits_negative_or_missing_frames() {
    let temp = TempDir::new("session-frame-ids");
    let workspace = temp.path().join("workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    let source_file = workspace.join("Program.cs");
    std::fs::write(&source_file, "class Program {}\n").unwrap();
    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let _capture = EventCapture::new(&manager.workspace_path().to_string());

    let cases = [
        ("zero", 0, false, Some(0)),
        ("positive", 42, false, Some(42)),
        ("negative", -1, false, None),
        ("missing", 100, true, None),
    ];
    for (label, frame_id, empty_stack, expected_frame_id) in cases {
        let (client, endpoint, behavior) = spawn_mock_bundle();
        {
            let mut guard = behavior.lock().unwrap();
            guard.stack_file = source_file.to_string_lossy().into_owned();
            guard.stack_frame_id = frame_id;
            guard.empty_stack = empty_stack;
        }
        set_launch_queue(&manager, vec![client]);
        let result = manager.launch_session(sample_launch_request(&workspace));
        assert!(result.started, "{label}: launch failed: {}", result.message);
        let session_id = result.session_id.unwrap();
        wait_for_session(
            &manager,
            session_id,
            |snapshot| snapshot.stage == DebugSessionStage::Running,
            Duration::from_secs(3),
        );
        emit_stopped(&endpoint, &behavior, "breakpoint", 10);
        let paused = wait_for_session(
            &manager,
            session_id,
            |snapshot| snapshot.stage == DebugSessionStage::Paused,
            Duration::from_secs(3),
        );
        assert_eq!(paused.stop_generation, 1, "{label}");
        assert_eq!(paused.active_frame_id, expected_frame_id, "{label}");
        if empty_stack {
            assert_eq!(paused.current_file, None, "{label}");
            assert_eq!(paused.current_line, None, "{label}");
        } else {
            assert_eq!(paused.current_line, Some(10), "{label}");
        }
        assert!(manager.stop_session(session_id).unwrap(), "{label}");
        endpoint.join();
    }
}

#[test]
fn session_terminal_capture_waits_for_delivery_after_exited_is_visible() {
    let temp = TempDir::new("terminal-delivery");
    let manager = Arc::new(DebugSessionManager::new(
        temp.path().to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let capture = EventCapture::new(manager.workspace_path());
    let (client, endpoint, _) = spawn_mock_bundle();
    set_launch_queue(&manager, vec![client]);
    let result = manager.launch_session(sample_launch_request(temp.path()));
    assert!(result.started, "launch failed: {}", result.message);
    let session_id = result.session_id.unwrap();

    let (snapshots, _) = capture
        .snapshots_changed
        .wait_timeout_while(
            capture.snapshots.lock().unwrap(),
            Duration::from_secs(3),
            |snapshots| {
                !snapshots.iter().any(|snapshot| {
                    snapshot.session_id == session_id
                        && snapshot.stage == DebugSessionStage::Running
                })
            },
        )
        .unwrap();
    assert!(snapshots.iter().any(|snapshot| {
        snapshot.session_id == session_id && snapshot.stage == DebugSessionStage::Running
    }));

    // Hold recording behind the state update to force the original race without a sleep.
    endpoint.emit("exited", json!({"exitCode": 0}));
    wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Exited,
        Duration::from_secs(3),
    );
    assert!(!snapshots.iter().any(|snapshot| {
        snapshot.session_id == session_id && snapshot.stage == DebugSessionStage::Exited
    }));
    drop(snapshots);
    capture.assert_one_terminal_event(session_id);
    endpoint.join();
}

#[test]
fn session_stop_at_entry_env_hot_reload_and_pause_gating() {
    let temp = TempDir::new("session-entry");
    let workspace = temp.path().join("workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    let source_file = workspace.join("Program.cs");
    std::fs::write(&source_file, "class Program {}\n").unwrap();
    let hot_dir = temp.path().join("hot-reload");
    std::fs::create_dir_all(&hot_dir).unwrap();
    std::fs::write(hot_dir.join("MinkHotReloadHook.dll"), b"hook").unwrap();
    std::fs::write(hot_dir.join("MinkHotReloadDelta.dll"), b"delta").unwrap();

    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let _capture = EventCapture::new(&manager.workspace_path().to_string());
    let (client, endpoint, behavior) = spawn_mock_bundle();
    {
        let mut guard = behavior.lock().unwrap();
        guard.stack_file = source_file.to_string_lossy().into_owned();
        guard.stack_line = 1;
        guard.emit_entry_stop = true;
    }
    set_launch_queue(&manager, vec![client]);
    manager.set_launch_preparer(|_, _| true);

    let mut request = sample_launch_request(&workspace);
    request.stop_at_entry = true;
    request.hot_reload_enabled = true;
    request.bundled_hot_reload_dir = Some(hot_dir.to_string_lossy().into_owned());
    let result = manager.launch_session(request);
    assert!(result.started, "launch failed: {}", result.message);
    let session_id = result.session_id.expect("session id");
    let paused = wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Paused,
        Duration::from_secs(3),
    );
    assert_eq!(paused.stop_reason, Some(DebugStopReason::Entry));
    assert_eq!(paused.current_line, Some(1));
    assert!(paused.hot_reload_supported);

    let requests = endpoint.requests();
    let launch_args = &find_request(&requests, "launch")["arguments"];
    assert_eq!(launch_args["stopAtEntry"], true);
    assert_eq!(launch_args["justMyCode"], true);
    assert_eq!(launch_args["enableStepFiltering"], true);
    assert_eq!(launch_args["env"]["FOO"], "bar");
    assert_eq!(launch_args["minkHotReload"], true);
    assert!(launch_args["env"].get("DOTNET_STARTUP_HOOKS").is_none());
    assert!(launch_args["env"].get("DOTNET_MODIFIABLE_ASSEMBLIES").is_none());
    assert!(launch_args["env"].get("MINK_HOT_RELOAD_DIR").is_none());
    assert!(launch_args["env"].get("MINK_HOT_RELOAD_SOCKET").is_none());

    assert!(manager.continue_session(session_id).unwrap());
    let running = wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(2),
    );
    assert_eq!(running.in_flight_command, None);
    assert!(manager.pause_session(session_id).unwrap());
    let pausing = manager.get_session(session_id).unwrap().snapshot();
    assert_eq!(pausing.stage, DebugSessionStage::Running);
    assert_eq!(pausing.in_flight_command, None);
    assert!(!manager.continue_session(session_id).unwrap());
    assert!(!manager.step_over(session_id).unwrap());
    assert_eq!(endpoint.count("pause"), 1);

    emit_stopped(&endpoint, &behavior, "pause", 2);
    let paused = wait_for_session(
        &manager,
        session_id,
        |snapshot| {
            snapshot.stage == DebugSessionStage::Paused
                && snapshot.stop_reason == Some(DebugStopReason::Pause)
        },
        Duration::from_secs(3),
    );
    assert_eq!(paused.in_flight_command, None);
    assert_eq!(paused.current_line, Some(2));
    assert_eq!(paused.stop_generation, 3);

    // Live exception-rule changes synchronize with the active session.
    manager
        .set_exception_rule("System.NullReferenceException", true, false)
        .unwrap();
    let latest_exc = endpoint
        .requests_of("setExceptionBreakpoints")
        .last()
        .cloned()
        .expect("setExceptionBreakpoints request");
    assert!(
        latest_exc["arguments"]["filterOptions"]
            .as_array()
            .unwrap()
            .iter()
            .any(|option| option["filterId"] == "all"
                && option["condition"] == "System.NullReferenceException")
    );

    let snapshots = manager.shutdown_all("workspace closed");
    assert!(
        snapshots
            .iter()
            .any(|snapshot| snapshot.session_id == session_id
                && snapshot.stage == DebugSessionStage::Exited)
    );
    wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Exited,
        Duration::from_secs(3),
    );
    let disconnect = &endpoint.requests_of("disconnect")[0]["arguments"];
    assert_eq!(disconnect["terminateDebuggee"], true);
    endpoint.join();
}

#[test]
fn session_hot_reload_without_adapter_capability_is_unavailable() {
    let temp = TempDir::new("no-hot-capability");
    let workspace = temp.path().join("workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    let source_file = workspace.join("Program.cs");
    std::fs::write(&source_file, "class Program {}\n").unwrap();
    let hot_dir = temp.path().join("hot-reload");
    std::fs::create_dir_all(&hot_dir).unwrap();
    std::fs::write(hot_dir.join("MinkHotReloadDelta.dll"), b"delta").unwrap();
    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let _capture = EventCapture::new(&manager.workspace_path().to_string());
    let (client, endpoint, behavior) = spawn_mock_bundle();
    let mut caps = mock_caps_json();
    caps.as_object_mut()
        .unwrap()
        .remove("supportsMinkHotReload");
    behavior.lock().unwrap().caps = caps;
    set_launch_queue(&manager, vec![client]);
    manager.set_launch_preparer(|_, _| true);
    let mut request = sample_launch_request(&workspace);
    request.hot_reload_enabled = true;
    request.bundled_hot_reload_dir = Some(hot_dir.to_string_lossy().into_owned());
    let result = manager.launch_session(request);
    assert!(result.started, "launch failed: {}", result.message);
    let session_id = result.session_id.expect("session id");
    let running = wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );
    assert!(!running.hot_reload_supported);
    let requests = endpoint.requests();
    let launch_args = &find_request(&requests, "launch")["arguments"];
    assert!(launch_args.get("minkHotReload").is_none());
    manager.shutdown_all("workspace closed");
    endpoint.join();
}

#[test]
fn session_restart_preserves_breakpoints_and_exception_settings() {
    let temp = TempDir::new("session-restart");
    let workspace = temp.path().join("workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    let source_file = workspace.join("Program.cs");
    std::fs::write(&source_file, "class Program {}\n").unwrap();
    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let capture = EventCapture::new(&manager.workspace_path().to_string());
    let (client_one, endpoint_one, behavior_one) = spawn_mock_bundle();
    let (client_two, endpoint_two, behavior_two) = spawn_mock_bundle();
    behavior_one.lock().unwrap().stack_file = source_file.to_string_lossy().into_owned();
    behavior_two.lock().unwrap().stack_file = source_file.to_string_lossy().into_owned();
    set_launch_queue(&manager, vec![client_one, client_two]);

    let mut spec = sample_source_spec(&source_file, 10);
    spec.condition = Some("x > 0".to_string());
    manager.upsert_source_breakpoint(spec);
    manager.upsert_function_breakpoint(FunctionBreakpointSpec {
        id: None,
        function_name: "App.Service.Run".to_string(),
        enabled: true,
        condition: None,
    });
    manager
        .set_exception_rule("System.NullReferenceException", true, false)
        .unwrap();

    let result = manager.launch_session(sample_launch_request(&workspace));
    assert!(result.started, "launch failed: {}", result.message);
    let old_id = result.session_id.unwrap();
    wait_for_session(
        &manager,
        old_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );
    emit_stopped(&endpoint_one, &behavior_one, "breakpoint", 10);
    let paused = wait_for_session(
        &manager,
        old_id,
        |snapshot| snapshot.stage == DebugSessionStage::Paused,
        Duration::from_secs(3),
    );
    let old_generation = paused.stop_generation;

    let restarted = manager.restart_session(old_id).expect("restart succeeds");
    assert!(restarted.started, "restart failed: {}", restarted.message);
    let new_id = restarted.session_id.expect("new session id");
    assert_ne!(new_id, old_id);
    wait_for_session(
        &manager,
        new_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );
    let old_snapshot = manager.get_session(old_id).unwrap().snapshot();
    assert_eq!(old_snapshot.stage, DebugSessionStage::Exited);
    assert_eq!(old_snapshot.current_line, None);
    assert_eq!(old_snapshot.active_frame_id, None);
    assert!(old_snapshot.stop_generation > old_generation);
    capture.assert_one_terminal_event(old_id);

    // Breakpoints and exception settings survive and are re-applied to the new adapter.
    let new_requests = endpoint_two.requests();
    let set_bp = find_request(&new_requests, "setBreakpoints");
    assert_eq!(set_bp["arguments"]["breakpoints"][0]["line"], 10);
    assert_eq!(set_bp["arguments"]["breakpoints"][0]["condition"], "x > 0");
    let set_fn = find_request(&new_requests, "setFunctionBreakpoints");
    assert_eq!(
        set_fn["arguments"]["breakpoints"][0]["name"],
        "App.Service.Run"
    );
    let set_exc = find_request(&new_requests, "setExceptionBreakpoints");
    assert!(
        set_exc["arguments"]["filterOptions"]
            .as_array()
            .unwrap()
            .iter()
            .any(|option| option["filterId"] == "all"
                && option["condition"] == "System.NullReferenceException")
    );
    let new_launch = &find_request(&new_requests, "launch")["arguments"];
    assert_eq!(
        new_launch["program"],
        workspace.join("App.dll").to_string_lossy().as_ref()
    );
    assert_eq!(new_launch["args"], json!(["--flag"]));

    let stored = manager.list_breakpoints();
    assert_eq!(stored.len(), 2);
    let source = stored
        .iter()
        .find(|bp| bp.requested_line == Some(10))
        .unwrap();
    assert_eq!(source.condition.as_deref(), Some("x > 0"));
    let function = stored.iter().find(|bp| bp.function_name.is_some()).unwrap();
    assert_eq!(function.function_name.as_deref(), Some("App.Service.Run"));
    assert_eq!(
        manager.list_exception_rules("NullReference")[0].break_when_thrown,
        true
    );
    endpoint_one.join();
    let _ = endpoint_two;
}

#[test]
fn session_attach_rejects_restart_detach_leaves_target_alive_and_shutdown_all_detaches() {
    let temp = TempDir::new("session-attach");
    let workspace = temp.path().join("workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let capture = EventCapture::new(&manager.workspace_path().to_string());

    let mut target = Command::new("sleep")
        .arg("30")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("spawn target");
    let target_pid = target.id();
    let (client_one, endpoint_one, behavior_one) = spawn_mock_bundle();
    set_attach_queue(&manager, vec![client_one]);

    let attach_request = DebugAttachRequest {
        pid: target_pid,
        process_name: Some("Worker".to_string()),
        just_my_code: true,
        step_over_properties_and_operators: true,
        diagnostic_tools_enabled: false,
        bundled_debugger_dir: None,
    };
    let result = manager.attach_session(attach_request.clone());
    assert!(result.started, "attach failed: {}", result.message);
    let session_id = result.session_id.unwrap();
    let running = wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );
    assert_eq!(running.ownership, DebugSessionOwnership::Attached);
    assert_eq!(running.pid, Some(target_pid));
    assert_eq!(running.process_name, "Worker");
    assert!(!running.hot_reload_supported);

    let requests = endpoint_one.requests();
    let attach_args = &find_request(&requests, "attach")["arguments"];
    assert_eq!(attach_args["processId"], target_pid);
    assert_eq!(attach_args["justMyCode"], true);
    assert_eq!(attach_args["enableStepFiltering"], true);

    let error = manager
        .restart_session(session_id)
        .expect_err("attached session cannot restart");
    let lower = error.to_lowercase();
    assert!(
        lower.contains("attached") && lower.contains("restart"),
        "error: {error}"
    );
    assert!(pid_alive(target_pid as i32));

    emit_stopped(&endpoint_one, &behavior_one, "breakpoint", 5);
    wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Paused,
        Duration::from_secs(3),
    );
    assert!(manager.detach_session(session_id).unwrap());
    let detached = wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Exited,
        Duration::from_secs(3),
    );
    assert_eq!(detached.ownership, DebugSessionOwnership::Attached);
    assert_eq!(detached.current_line, None);
    assert!(
        pid_alive(target_pid as i32),
        "detach must leave attached target running"
    );
    capture.assert_one_terminal_event(session_id);
    let disconnect = &endpoint_one.requests_of("disconnect")[0]["arguments"];
    assert_eq!(disconnect["terminateDebuggee"], false);
    assert!(!manager.detach_session(session_id).unwrap());

    // Attaching to an exited process fails with an actionable error and creates no session.
    let mut dead = Command::new("sleep")
        .arg("30")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("spawn dead target");
    let dead_pid = dead.id();
    let _ = dead.kill();
    let _ = dead.wait();
    let sessions_before = manager.list_sessions().len();
    let failed = manager.attach_session(DebugAttachRequest {
        pid: dead_pid,
        ..attach_request.clone()
    });
    assert!(!failed.started);
    assert!(failed.session_id.is_none());
    assert!(failed.error_state.is_some());
    assert!(failed.message.to_lowercase().contains("exited"));
    assert_eq!(manager.list_sessions().len(), sessions_before);

    // shutdown_all detaches attached sessions and never kills their targets.
    let mut target_two = Command::new("sleep")
        .arg("30")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("spawn target two");
    let target_two_pid = target_two.id();
    let (client_two, endpoint_two, behavior_two) = spawn_mock_bundle();
    set_attach_queue(&manager, vec![client_two]);
    let second = manager.attach_session(DebugAttachRequest {
        pid: target_two_pid,
        process_name: Some("WorkerTwo".to_string()),
        ..attach_request
    });
    assert!(second.started, "second attach failed: {}", second.message);
    let second_id = second.session_id.unwrap();
    wait_for_session(
        &manager,
        second_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );
    emit_stopped(&endpoint_two, &behavior_two, "breakpoint", 7);
    wait_for_session(
        &manager,
        second_id,
        |snapshot| snapshot.stage == DebugSessionStage::Paused,
        Duration::from_secs(3),
    );
    let snapshots = manager.shutdown_all("workspace closed");
    assert!(
        snapshots
            .iter()
            .any(|snapshot| snapshot.session_id == second_id
                && snapshot.stage == DebugSessionStage::Exited)
    );
    assert!(pid_alive(target_pid as i32));
    assert!(pid_alive(target_two_pid as i32));
    capture.assert_one_terminal_event(second_id);
    endpoint_one.join();
    endpoint_two.join();

    let _ = target.kill();
    let _ = target.wait();
    let _ = target_two.kill();
    let _ = target_two.wait();
}

#[test]
fn session_in_flight_rapid_step_gating() {
    let temp = TempDir::new("session-gating");
    let workspace = temp.path().join("workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    let source_file = workspace.join("Program.cs");
    std::fs::write(&source_file, "class Program {}\n").unwrap();
    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let _capture = EventCapture::new(&manager.workspace_path().to_string());
    let (client, endpoint, behavior) = spawn_mock_bundle();
    behavior.lock().unwrap().stack_file = source_file.to_string_lossy().into_owned();
    set_launch_queue(&manager, vec![client]);

    let result = manager.launch_session(sample_launch_request(&workspace));
    assert!(result.started, "launch failed: {}", result.message);
    let session_id = result.session_id.unwrap();
    wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );
    emit_stopped(&endpoint, &behavior, "breakpoint", 10);
    let paused = wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Paused,
        Duration::from_secs(3),
    );
    let generation = paused.stop_generation;

    assert!(manager.step_over(session_id).unwrap());
    let stepping = manager.get_session(session_id).unwrap().snapshot();
    assert_eq!(stepping.stage, DebugSessionStage::Running);
    assert_eq!(stepping.in_flight_command, None);
    assert_eq!(stepping.active_step.as_deref(), Some("stepOver"));
    assert_eq!(stepping.current_line, None);
    assert_eq!(stepping.stop_generation, generation + 1);
    assert_eq!(endpoint.count("next"), 1);

    // Rapid duplicate step/continue commands are dropped until the stop settles.
    assert!(!manager.step_over(session_id).unwrap());
    assert!(!manager.step_into(session_id).unwrap());
    assert!(!manager.step_out(session_id).unwrap());
    assert!(!manager.continue_session(session_id).unwrap());
    assert_eq!(endpoint.count("next"), 1);
    assert_eq!(endpoint.count("stepIn"), 0);
    assert_eq!(endpoint.count("stepOut"), 0);
    assert_eq!(endpoint.count("continue"), 0);

    emit_stopped(&endpoint, &behavior, "step", 11);
    let stepped = wait_for_session(
        &manager,
        session_id,
        |snapshot| {
            snapshot.stage == DebugSessionStage::Paused
                && snapshot.stop_generation == generation + 2
        },
        Duration::from_secs(3),
    );
    assert_eq!(stepped.in_flight_command, None);
    assert_eq!(stepped.current_line, Some(11));
    assert_eq!(stepped.stop_reason, Some(DebugStopReason::Step));

    assert!(manager.step_into(session_id).unwrap());
    assert_eq!(
        manager
            .get_session(session_id)
            .unwrap()
            .snapshot()
            .active_step
            .as_deref(),
        Some("stepIn")
    );
    assert_eq!(endpoint.count("stepIn"), 1);
    emit_stopped(&endpoint, &behavior, "step", 12);
    wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Paused && snapshot.current_line == Some(12),
        Duration::from_secs(3),
    );
    assert!(manager.step_out(session_id).unwrap());
    assert_eq!(endpoint.count("stepOut"), 1);
    emit_stopped(&endpoint, &behavior, "step", 13);
    wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Paused && snapshot.current_line == Some(13),
        Duration::from_secs(3),
    );
    for request in endpoint.requests_of("next") {
        assert_eq!(request["arguments"]["threadId"], 1);
    }
    assert!(manager.stop_session(session_id).unwrap());
    endpoint.join();
}

#[test]
fn session_multi_session_isolation_and_background_badge() {
    let temp = TempDir::new("session-multi");
    let workspace = temp.path().join("workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    let source_file = workspace.join("Program.cs");
    std::fs::write(&source_file, "class Program {}\n").unwrap();
    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let capture = EventCapture::new(&manager.workspace_path().to_string());
    let (client_a, endpoint_a, behavior_a) = spawn_mock_bundle();
    let (client_b, endpoint_b, behavior_b) = spawn_mock_bundle();
    behavior_a.lock().unwrap().stack_file = source_file.to_string_lossy().into_owned();
    behavior_b.lock().unwrap().stack_file = source_file.to_string_lossy().into_owned();
    set_launch_queue(&manager, vec![client_a, client_b]);

    let result_a = manager.launch_session(sample_launch_request(&workspace));
    assert!(result_a.started);
    let id_a = result_a.session_id.unwrap();
    wait_for_session(
        &manager,
        id_a,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );
    emit_stopped(&endpoint_a, &behavior_a, "breakpoint", 10);
    let paused_a = wait_for_session(
        &manager,
        id_a,
        |snapshot| snapshot.stage == DebugSessionStage::Paused,
        Duration::from_secs(3),
    );
    let result_b = manager.launch_session(sample_launch_request(&workspace));
    assert!(result_b.started);
    let id_b = result_b.session_id.unwrap();
    assert_ne!(id_a, id_b);
    wait_for_session(
        &manager,
        id_b,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );

    let selected = manager.select_active_session(id_a).unwrap();
    assert_eq!(selected.session_id, id_a);
    assert_eq!(manager.active_session_id(), Some(id_a));
    assert!(!selected.has_unseen_background_stop);

    emit_stopped(&endpoint_b, &behavior_b, "breakpoint", 20);
    let paused_b = wait_for_session(
        &manager,
        id_b,
        |snapshot| snapshot.stage == DebugSessionStage::Paused && snapshot.current_line == Some(20),
        Duration::from_secs(3),
    );
    assert!(paused_b.has_unseen_background_stop);
    assert_eq!(
        manager.active_session_id(),
        Some(id_a),
        "background stop must not steal focus"
    );
    assert_eq!(paused_b.stop_generation, 1);
    let unchanged_a = manager.get_session(id_a).unwrap().snapshot();
    assert_eq!(unchanged_a.stage, DebugSessionStage::Paused);
    assert_eq!(unchanged_a.stop_generation, paused_a.stop_generation);
    assert_eq!(unchanged_a.current_line, Some(10));
    assert_eq!(unchanged_a.active_frame_id, paused_a.active_frame_id);

    let selected_b = manager.select_active_session(id_b).unwrap();
    assert!(!selected_b.has_unseen_background_stop);
    assert_eq!(manager.active_session_id(), Some(id_b));
    manager.select_active_session(id_a).unwrap();

    // Stopping background session B leaves A intact and ignores late events from B.
    assert!(manager.stop_session(id_b).unwrap());
    wait_for_session(
        &manager,
        id_b,
        |snapshot| snapshot.stage == DebugSessionStage::Exited,
        Duration::from_secs(3),
    );
    let stopped_b = manager.get_session(id_b).unwrap().snapshot();
    let b_generation = stopped_b.stop_generation;
    endpoint_b.emit(
        "stopped",
        json!({"reason": "breakpoint", "threadId": 1, "allThreadsStopped": true}),
    );
    endpoint_b.emit("exited", json!({"exitCode": 0}));
    thread::sleep(Duration::from_millis(80));
    let after_late_events = manager.get_session(id_b).unwrap().snapshot();
    assert_eq!(after_late_events.stage, DebugSessionStage::Exited);
    assert_eq!(after_late_events.stop_generation, b_generation);
    capture.assert_one_terminal_event(id_b);

    let intact_a = manager.get_session(id_a).unwrap().snapshot();
    assert_eq!(intact_a.stage, DebugSessionStage::Paused);
    assert_eq!(intact_a.stop_generation, unchanged_a.stop_generation);
    assert_eq!(intact_a.current_line, Some(10));
    assert_eq!(intact_a.active_frame_id, unchanged_a.active_frame_id);
    assert_eq!(manager.active_session_id(), Some(id_a));
    assert_eq!(endpoint_a.count("disconnect"), 0);
    endpoint_b.join();
    endpoint_a.emit("exited", json!({"exitCode": 0}));
    wait_for_session(
        &manager,
        id_a,
        |snapshot| snapshot.stage == DebugSessionStage::Exited,
        Duration::from_secs(3),
    );
    endpoint_a.join();
    capture.assert_one_terminal_event(id_a);
}

#[test]
fn session_transient_run_to_cursor_cleanup_preserves_user_breakpoint_same_line() {
    let temp = TempDir::new("session-runtocursor");
    let workspace = temp.path().join("workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    let source_file = workspace.join("Program.cs");
    std::fs::write(&source_file, "class Program {}\n").unwrap();
    let canonical_file = canonicalize_or_normalize(&source_file.to_string_lossy());
    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let _capture = EventCapture::new(&manager.workspace_path().to_string());
    let (client, endpoint, behavior) = spawn_mock_bundle();
    behavior.lock().unwrap().stack_file = source_file.to_string_lossy().into_owned();
    set_launch_queue(&manager, vec![client]);

    let mut spec = sample_source_spec(&source_file, 11);
    spec.condition = Some("x > 0".to_string());
    let user_bp = manager.upsert_source_breakpoint(spec);

    let result = manager.launch_session(sample_launch_request(&workspace));
    assert!(result.started);
    let session_id = result.session_id.unwrap();
    wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );
    emit_stopped(&endpoint, &behavior, "breakpoint", 5);
    let paused = wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Paused,
        Duration::from_secs(3),
    );

    assert!(
        manager
            .run_to_location(session_id, &source_file.to_string_lossy(), 12)
            .unwrap()
    );
    let running = manager.get_session(session_id).unwrap().snapshot();
    assert_eq!(running.stage, DebugSessionStage::Running);
    assert_eq!(running.in_flight_command, None);
    assert_eq!(running.active_step.as_deref(), Some("runToLocation"));
    assert_eq!(running.stop_generation, paused.stop_generation + 1);
    let transient = manager
        .breakpoint_store()
        .lock()
        .unwrap()
        .transient_stop_for_session(session_id)
        .expect("transient stored");
    assert_eq!(transient.line, 12);
    assert_eq!(transient.canonical_path, canonical_file);
    let last_bp = endpoint
        .requests_of("setBreakpoints")
        .last()
        .cloned()
        .unwrap();
    let lines: Vec<u64> = last_bp["arguments"]["breakpoints"]
        .as_array()
        .unwrap()
        .iter()
        .map(|bp| bp["line"].as_u64().unwrap())
        .collect();
    assert_eq!(lines, vec![11, 12]);
    assert_eq!(last_bp["arguments"]["breakpoints"][0]["condition"], "x > 0");
    assert!(
        manager
            .list_breakpoints()
            .iter()
            .all(|bp| bp.canonical_path.as_deref() == Some(canonical_file.as_str()))
    );
    assert_eq!(manager.list_breakpoints().len(), 1);

    emit_stopped(&endpoint, &behavior, "breakpoint", 12);
    let stopped = wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Paused && snapshot.current_line == Some(12),
        Duration::from_secs(3),
    );
    assert_eq!(stopped.stop_reason, Some(DebugStopReason::RunToCursor));
    assert_eq!(stopped.in_flight_command, None);
    assert!(
        manager
            .breakpoint_store()
            .lock()
            .unwrap()
            .transient_stop_for_session(session_id)
            .is_none()
    );
    let last_bp = endpoint
        .requests_of("setBreakpoints")
        .last()
        .cloned()
        .unwrap();
    let lines: Vec<u64> = last_bp["arguments"]["breakpoints"]
        .as_array()
        .unwrap()
        .iter()
        .map(|bp| bp["line"].as_u64().unwrap())
        .collect();
    assert_eq!(
        lines,
        vec![11],
        "cleanup must restore user breakpoints on stop"
    );
    let after = manager.list_breakpoints();
    assert_eq!(after.len(), 1);
    assert_eq!(after[0].id, user_bp.id);
    assert_eq!(after[0].condition.as_deref(), Some("x > 0"));
    assert!(after[0].enabled);

    // Run to cursor on the same line as a user breakpoint merges without duplicate.
    assert!(
        manager
            .run_to_location(session_id, &source_file.to_string_lossy(), 11)
            .unwrap()
    );
    let last_bp = endpoint
        .requests_of("setBreakpoints")
        .last()
        .cloned()
        .unwrap();
    let lines: Vec<u64> = last_bp["arguments"]["breakpoints"]
        .as_array()
        .unwrap()
        .iter()
        .map(|bp| bp["line"].as_u64().unwrap())
        .collect();
    assert_eq!(lines, vec![11]);
    emit_stopped(&endpoint, &behavior, "breakpoint", 11);
    let stopped = wait_for_session(
        &manager,
        session_id,
        |snapshot| {
            snapshot.stage == DebugSessionStage::Paused
                && snapshot.stop_reason == Some(DebugStopReason::RunToCursor)
                && snapshot.current_line == Some(11)
        },
        Duration::from_secs(3),
    );
    assert_eq!(stopped.stop_reason, Some(DebugStopReason::RunToCursor));
    assert!(
        manager
            .breakpoint_store()
            .lock()
            .unwrap()
            .transient_stop_for_session(session_id)
            .is_none()
    );
    let after = manager.list_breakpoints();
    assert_eq!(after.len(), 1);
    assert_eq!(after[0].id, user_bp.id);
    assert_eq!(after[0].condition.as_deref(), Some("x > 0"));
    let last_bp = endpoint
        .requests_of("setBreakpoints")
        .last()
        .cloned()
        .unwrap();
    assert_eq!(
        last_bp["arguments"]["breakpoints"]
            .as_array()
            .unwrap()
            .len(),
        1
    );

    // Interruption by another stop also clears the transient request cleanly.
    assert!(
        manager
            .run_to_location(session_id, &source_file.to_string_lossy(), 20)
            .unwrap()
    );
    let last_bp = endpoint
        .requests_of("setBreakpoints")
        .last()
        .cloned()
        .unwrap();
    let lines: Vec<u64> = last_bp["arguments"]["breakpoints"]
        .as_array()
        .unwrap()
        .iter()
        .map(|bp| bp["line"].as_u64().unwrap())
        .collect();
    assert_eq!(lines, vec![11, 20]);
    emit_stopped(&endpoint, &behavior, "breakpoint", 11);
    wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Paused && snapshot.current_line == Some(11),
        Duration::from_secs(3),
    );
    assert!(
        manager
            .breakpoint_store()
            .lock()
            .unwrap()
            .transient_stop_for_session(session_id)
            .is_none()
    );
    let last_bp = endpoint
        .requests_of("setBreakpoints")
        .last()
        .cloned()
        .unwrap();
    let lines: Vec<u64> = last_bp["arguments"]["breakpoints"]
        .as_array()
        .unwrap()
        .iter()
        .map(|bp| bp["line"].as_u64().unwrap())
        .collect();
    assert_eq!(lines, vec![11]);
    let after = manager.list_breakpoints();
    assert_eq!(after.len(), 1);
    assert_eq!(after[0].id, user_bp.id);
    assert_eq!(after[0].condition.as_deref(), Some("x > 0"));
    assert!(manager.stop_session(session_id).unwrap());
    endpoint.join();
}

#[test]
fn session_hit_count_emulation_skips_unmatched_hits() {
    let temp = TempDir::new("session-hitcount");
    let workspace = temp.path().join("workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    let source_file = workspace.join("Program.cs");
    std::fs::write(&source_file, "class Program {}\n").unwrap();
    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let capture = EventCapture::new(&manager.workspace_path().to_string());
    let (client, endpoint, behavior) = spawn_mock_bundle();
    behavior.lock().unwrap().stack_file = source_file.to_string_lossy().into_owned();
    set_launch_queue(&manager, vec![client]);

    let mut spec = sample_source_spec(&source_file, 10);
    spec.hit_count_operator = Some(HitCountOperator::Equal);
    spec.hit_count_value = Some(2);
    manager.upsert_source_breakpoint(spec);

    let result = manager.launch_session(sample_launch_request(&workspace));
    assert!(result.started);
    let session_id = result.session_id.unwrap();
    wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );

    // First hit does not satisfy `== 2`: auto-continue without pausing.
    emit_stopped(&endpoint, &behavior, "breakpoint", 10);
    assert!(wait_until(
        || endpoint.count("continue") == 1,
        Duration::from_secs(3)
    ));
    thread::sleep(Duration::from_millis(80));
    let still_running = manager.get_session(session_id).unwrap().snapshot();
    assert_eq!(still_running.stage, DebugSessionStage::Running);
    assert_eq!(still_running.stop_generation, 0);
    assert_eq!(
        capture.count_stage(session_id, DebugSessionStage::Paused),
        0
    );
    assert_eq!(endpoint.count("continue"), 1);

    // Second hit satisfies `== 2`: pause.
    emit_stopped(&endpoint, &behavior, "breakpoint", 10);
    let paused = wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Paused,
        Duration::from_secs(3),
    );
    assert_eq!(paused.stop_generation, 1);
    assert_eq!(paused.stop_reason, Some(DebugStopReason::Breakpoint));
    assert_eq!(paused.current_line, Some(10));
    assert_eq!(endpoint.count("continue"), 1);
    assert_eq!(
        capture.count_stage(session_id, DebugSessionStage::Paused),
        1
    );

    // Resuming and hitting again exceeds the equality target, so it auto-skips.
    assert!(manager.continue_session(session_id).unwrap());
    assert!(wait_until(
        || endpoint.count("continue") == 2,
        Duration::from_secs(2)
    ));
    emit_stopped(&endpoint, &behavior, "breakpoint", 10);
    assert!(wait_until(
        || endpoint.count("continue") == 3,
        Duration::from_secs(3)
    ));
    thread::sleep(Duration::from_millis(80));
    let still_running = manager.get_session(session_id).unwrap().snapshot();
    assert_eq!(still_running.stage, DebugSessionStage::Running);
    assert_eq!(still_running.stop_generation, 2);
    assert_eq!(
        capture.count_stage(session_id, DebugSessionStage::Paused),
        1
    );
    endpoint.emit("exited", json!({"exitCode": 0}));
    wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Exited,
        Duration::from_secs(3),
    );
    endpoint.join();
}

#[test]
fn session_stop_during_starting_reports_single_terminal() {
    let temp = TempDir::new("session-starting-stop");
    let workspace = temp.path().join("workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let capture = EventCapture::new(&manager.workspace_path().to_string());
    let (client, endpoint, behavior) = spawn_mock_bundle();
    behavior.lock().unwrap().ignore_launch = true;
    set_launch_queue(&manager, vec![client]);

    let launch_manager = manager.clone();
    let launch_thread =
        thread::spawn(move || launch_manager.launch_session(sample_launch_request(&workspace)));
    let starting = {
        let deadline = Instant::now() + Duration::from_secs(3);
        loop {
            let found = capture
                .snapshots
                .lock()
                .unwrap()
                .iter()
                .find(|snapshot| {
                    snapshot.stage == DebugSessionStage::Starting
                        && snapshot.workspace_path == manager.workspace_path()
                })
                .cloned();
            if let Some(snapshot) = found {
                break snapshot;
            }
            assert!(Instant::now() < deadline, "never saw Starting snapshot");
            thread::sleep(Duration::from_millis(5));
        }
    };
    let session_id = starting.session_id;
    assert!(manager.stop_session(session_id).unwrap());
    let result = launch_thread.join().expect("launch thread");
    assert!(!result.started);
    assert_eq!(result.session_id, Some(session_id));
    assert_eq!(result.error_state.as_deref(), Some("stopped"));
    let final_snapshot = manager.get_session(session_id).unwrap().snapshot();
    assert_eq!(final_snapshot.stage, DebugSessionStage::Exited);
    capture.assert_one_terminal_event(session_id);
    assert_eq!(
        capture.count_stage(session_id, DebugSessionStage::Failed),
        0
    );
    let disconnect = &endpoint.requests_of("disconnect")[0]["arguments"];
    assert_eq!(disconnect["terminateDebuggee"], true);
    endpoint.join();
}

// ---------------------------------------------------------------------------
// Real bundled netcoredbg end-to-end test (#116, #118, #122)
// ---------------------------------------------------------------------------

fn find_bundled_netcoredbg() -> Option<PathBuf> {
    let candidates = [
        std::env::var_os("NETCOREDBG_PATH").map(PathBuf::from),
        std::env::var_os("HOME")
            .map(|home| PathBuf::from(home).join(".mink/tools/netcoredbg/netcoredbg")),
        std::env::var_os("HOME")
            .map(|home| PathBuf::from(home).join(".mink/tools/netcoredbg/netcoredbg/netcoredbg")),
        Some(
            Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../../src/desktop/features/Resources/netcoredbg/netcoredbg"),
        ),
    ];
    for candidate in candidates.into_iter().flatten() {
        if candidate.is_file() {
            return Some(candidate);
        }
        let nested = candidate.join("netcoredbg");
        if nested.is_file() {
            return Some(nested);
        }
    }
    None
}

fn dotnet_major_version() -> Option<String> {
    let output = Command::new("dotnet").arg("--version").output().ok()?;
    if !output.status.success() {
        return None;
    }
    let version = String::from_utf8_lossy(&output.stdout);
    let major = version.trim().split('.').next()?.to_string();
    if major.chars().all(|c| c.is_ascii_digit()) && !major.is_empty() {
        Some(major)
    } else {
        None
    }
}

fn netcoredbg_process_present(program_path: &Path) -> bool {
    let needle = program_path.to_string_lossy().into_owned();
    if let Ok(output) = Command::new("ps").args(["-axo", "pid=,args="]).output() {
        let text = String::from_utf8_lossy(&output.stdout);
        if text.lines().any(|line| line.contains(&needle)) {
            return true;
        }
    }
    false
}

#[test]
fn netcoredbg_real_e2e_breakpoint_step_over_exit_and_no_orphans() {
    let Some(major) = dotnet_major_version() else {
        eprintln!("skipping netcoredbg E2E: dotnet is not available");
        return;
    };
    let Some(netcoredbg) = find_bundled_netcoredbg() else {
        eprintln!("skipping netcoredbg E2E: bundled netcoredbg is not available");
        return;
    };
    let temp = TempDir::new("netcoredbg-e2e");
    let workspace = temp.path().join("workspace");
    let app_dir = workspace.join("app");
    std::fs::create_dir_all(&app_dir).unwrap();
    let framework = format!("net{major}.0");
    let project = app_dir.join("app.csproj");
    std::fs::write(
        &project,
        format!(
            r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>{framework}</TargetFramework>
    <Nullable>enable</Nullable>
    <ImplicitUsings>enable</ImplicitUsings>
    <DebugType>portable</DebugType>
  </PropertyGroup>
</Project>
"#
        ),
    )
    .unwrap();
    let source_file = app_dir.join("Program.cs");
    let program_source = r#"using System;

static int Add(int a, int b)
{
    return a + b;
}

int total = 0;
for (int i = 1; i <= 3; i++)
{
    total = Add(total, i);
    Console.WriteLine($"i={i} total={total}");
}
Console.WriteLine("done");
"#;
    std::fs::write(&source_file, program_source).unwrap();
    let breakpoint_line = program_source
        .lines()
        .position(|line| line.contains("total = Add(total, i);"))
        .unwrap() as u32
        + 1;
    let build = Command::new("dotnet")
        .args(["build", "-c", "Debug", "--nologo", "-v:q"])
        .current_dir(&app_dir)
        .env("DOTNET_CLI_TELEMETRY_OPTOUT", "1")
        .env("DOTNET_NOLOGO", "1")
        .env("DOTNET_SKIP_FIRST_TIME_EXPERIENCE", "1")
        .output()
        .expect("run dotnet build");
    assert!(
        build.status.success(),
        "dotnet build failed:\n{}\n{}",
        String::from_utf8_lossy(&build.stdout),
        String::from_utf8_lossy(&build.stderr)
    );
    let program_path = app_dir.join("bin/Debug").join(&framework).join("app.dll");
    assert!(
        program_path.is_file(),
        "missing built assembly {}",
        program_path.display()
    );
    let canonical_source = canonicalize_or_normalize(&source_file.to_string_lossy());

    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let capture = EventCapture::new(&manager.workspace_path().to_string());
    let mut spec = sample_source_spec(&source_file, breakpoint_line);
    spec.condition = None;
    manager.upsert_source_breakpoint(spec);

    let bundled_dir = netcoredbg.parent().map(|parent| parent.to_path_buf());
    let launch_request = DebugLaunchRequest {
        project_path: project.to_string_lossy().into_owned(),
        target_path: project.to_string_lossy().into_owned(),
        program_path: program_path.to_string_lossy().into_owned(),
        working_dir: app_dir.to_string_lossy().into_owned(),
        args: Vec::new(),
        env: Vec::new(),
        configuration: "Debug".to_string(),
        framework: Some(framework.clone()),
        profile_name: None,
        stop_at_entry: false,
        just_my_code: true,
        step_over_properties_and_operators: true,
        hot_reload_enabled: false,
        diagnostic_tools_enabled: false,
        bundled_debugger_dir: bundled_dir.map(|dir| dir.to_string_lossy().into_owned()),
        bundled_hot_reload_dir: None,
        application_input: false,
        application_url: None,
        launch_browser: false,
        launch_url: None,
    };
    let result = manager.launch_session(launch_request.clone());
    assert!(result.started, "launch failed: {}", result.message);
    let session_id = result.session_id.expect("session id");
    let paused = wait_for_session(
        &manager,
        session_id,
        |snapshot| {
            snapshot.stage == DebugSessionStage::Paused
                && snapshot.stop_reason == Some(DebugStopReason::Breakpoint)
        },
        Duration::from_secs(20),
    );
    assert_eq!(paused.current_line, Some(breakpoint_line));
    assert_eq!(
        paused.current_file.as_deref(),
        Some(canonical_source.as_str())
    );
    let debuggee_pid = paused.pid.expect("debuggee pid");
    let client = manager.get_client(session_id).expect("client");
    let adapter_pid = client.adapter_pid().expect("adapter pid") as i32;
    assert!(pid_alive(adapter_pid));
    assert!(pid_alive(debuggee_pid as i32));

    assert!(
        wait_until(
            || {
                manager
                    .breakpoint_bindings()
                    .iter()
                    .any(|binding| binding.bound_line == Some(breakpoint_line))
            },
            Duration::from_secs(5)
        ),
        "breakpoint should bind to line {breakpoint_line}: {:?}",
        manager.breakpoint_bindings()
    );
    let bound = manager.breakpoint_bindings().remove(0);
    assert_eq!(
        bound.state,
        mink_runtime::debug::model::BreakpointVerificationState::Verified
    );
    assert_eq!(bound.bound_line, Some(breakpoint_line));

    let generation = paused.stop_generation;
    assert!(manager.step_over(session_id).unwrap());
    let stepped = wait_for_session(
        &manager,
        session_id,
        |snapshot| {
            snapshot.stage == DebugSessionStage::Paused && snapshot.stop_generation > generation
        },
        Duration::from_secs(10),
    );
    assert_eq!(stepped.current_line, Some(breakpoint_line + 1));
    assert_eq!(stepped.in_flight_command, None);

    // Remove the loop breakpoint so Continue runs to completion.
    assert!(manager.delete_breakpoint(&bound.breakpoint_id));
    assert!(manager.continue_session(session_id).unwrap());
    let exited = wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Exited,
        Duration::from_secs(15),
    );
    assert!(exited.stop_generation > stepped.stop_generation);
    capture.assert_one_terminal_event(session_id);
    assert!(
        wait_until(
            || !pid_alive(adapter_pid) && !pid_alive(debuggee_pid as i32),
            Duration::from_secs(6)
        ),
        "orphan processes remain: adapter={} alive={} debuggee={} alive={}",
        adapter_pid,
        pid_alive(adapter_pid),
        debuggee_pid,
        pid_alive(debuggee_pid as i32)
    );
    assert!(
        !netcoredbg_process_present(&program_path),
        "debuggee process still listed after exit"
    );

    // Launch again with a breakpoint and verify Stop terminates both debuggee and adapter cleanly.
    manager.upsert_source_breakpoint(sample_source_spec(&source_file, breakpoint_line));
    let second = manager.launch_session(launch_request);
    assert!(second.started, "second launch failed: {}", second.message);
    let second_id = second.session_id.unwrap();
    let second_paused = wait_for_session(
        &manager,
        second_id,
        |snapshot| snapshot.stage == DebugSessionStage::Paused,
        Duration::from_secs(20),
    );
    let second_debuggee = second_paused.pid.expect("second debuggee pid");
    let second_adapter = manager
        .get_client(second_id)
        .unwrap()
        .adapter_pid()
        .expect("second adapter pid") as i32;
    assert!(manager.stop_session(second_id).unwrap());
    let stopped = manager.get_session(second_id).unwrap().snapshot();
    assert_eq!(stopped.stage, DebugSessionStage::Exited);
    capture.assert_one_terminal_event(second_id);
    assert!(
        wait_until(
            || !pid_alive(second_adapter) && !pid_alive(second_debuggee as i32),
            Duration::from_secs(6)
        ),
        "Stop left orphan processes: adapter={} alive={} debuggee={} alive={}",
        second_adapter,
        pid_alive(second_adapter),
        second_debuggee,
        pid_alive(second_debuggee as i32)
    );
    assert!(!netcoredbg_process_present(&program_path));
}

#[test]
fn fast_exiting_launch_reports_started_and_natural_exit_reassigns_active_session() {
    let temp = TempDir::new("fast-exit-reassign");
    let workspace = temp.path();
    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        workspace.join("storage"),
    ));

    // 1. A program that exits cleanly before configurationDone finishes startup
    //    must report started: true (not "stopped during startup").
    let (fast_client, _fast_endpoint) = MockEndpoint::spawn(|request, responder| {
        match request["command"].as_str().unwrap_or("") {
            "initialize" => {
                responder.respond(
                    request,
                    json!({"capabilities": {"supportsConfigurationDoneRequest": true}}),
                );
                responder.emit("initialized", json!({}));
            }
            "launch" => {
                responder.respond(request, json!({}));
                responder.emit("exited", json!({"exitCode": 0}));
                responder.emit("terminated", json!({}));
            }
            _ => responder.respond(request, json!({})),
        }
    });
    set_launch_queue(&manager, vec![fast_client]);
    let fast_result = manager.launch_session(sample_launch_request(workspace));
    assert!(
        fast_result.started,
        "clean fast exit should report started=true, got: {fast_result:?}"
    );
    assert!(
        fast_result.error_state.is_none(),
        "clean fast exit should not report error_state, got: {fast_result:?}"
    );

    // 2. When the active session exits naturally while another live session
    //    exists, active_session_id reassigns to the remaining live session.
    let (client_a, endpoint_a, _) = spawn_mock_bundle();
    let (client_b, endpoint_b, _) = spawn_mock_bundle();
    set_launch_queue(&manager, vec![client_a, client_b]);

    let first = manager.launch_session(sample_launch_request(workspace));
    assert!(first.started);
    let session_a = first.session_id.unwrap();
    let second = manager.launch_session(sample_launch_request(workspace));
    assert!(second.started);
    let session_b = second.session_id.unwrap();
    assert_eq!(manager.active_session_id(), Some(session_b));

    endpoint_b.emit("exited", json!({"exitCode": 0}));
    let _ = wait_for_session(
        &manager,
        session_b,
        |snapshot| snapshot.stage == DebugSessionStage::Exited,
        Duration::from_secs(5),
    );
    assert!(
        wait_until(
            || manager.active_session_id() == Some(session_a),
            Duration::from_secs(3)
        ),
        "expected active_session_id to reassign to {session_a}, got {:?}",
        manager.active_session_id()
    );

    endpoint_a.emit("exited", json!({"exitCode": 0}));
    let _ = wait_for_session(
        &manager,
        session_a,
        |snapshot| snapshot.stage == DebugSessionStage::Exited,
        Duration::from_secs(5),
    );
}

#[test]
fn exhausted_equal_breakpoints_stop_adapter_loop_and_preserve_other_breakpoints() {
    for (hit_ids, thread_id) in [
        (json!([1]), Some(1)),
        (json!([]), Some(1)),
        (json!([999]), Some(1)),
        (json!([1]), None),
    ] {
        let temp = TempDir::new("equal-tight-loop");
        let workspace = temp.path().join("workspace");
        std::fs::create_dir_all(&workspace).unwrap();
        let source = workspace.join("Program.cs");
        std::fs::write(&source, "class Program {}\n").unwrap();
        let manager = Arc::new(DebugSessionManager::new(
            workspace.to_string_lossy().into_owned(),
            temp.path().join("storage"),
        ));
        let (client, endpoint, behavior) = spawn_mock_bundle();
        {
            let mut state = behavior.lock().unwrap();
            state.stack_file = source.to_string_lossy().into_owned();
            state.loop_remaining = Some(99_999);
        }
        set_launch_queue(&manager, vec![client]);
        let mut spec = sample_source_spec(&source, 10);
        spec.hit_count_operator = Some(HitCountOperator::Equal);
        spec.hit_count_value = Some(2);
        let record = manager.upsert_source_breakpoint(spec);
        let other = manager.upsert_source_breakpoint(sample_source_spec(&source, 20));
        let id = manager
            .launch_session(sample_launch_request(&workspace))
            .session_id
            .unwrap();
        wait_for_session(
            &manager,
            id,
            |s| s.stage == DebugSessionStage::Running,
            Duration::from_secs(3),
        );
        endpoint.emit(
            "stopped",
            json!({"reason": "breakpoint", "threadId": thread_id, "hitBreakpointIds": hit_ids}),
        );
        let paused = wait_for_session(
            &manager,
            id,
            |s| s.stage == DebugSessionStage::Paused,
            Duration::from_secs(3),
        );
        assert_eq!(
            paused.current_file.as_deref(),
            Some(source.to_str().unwrap())
        );
        assert_eq!(paused.current_line, Some(10));
        assert_eq!(paused.current_column, Some(1));
        assert_eq!(paused.active_frame_id, Some(100));
        assert_eq!(
            endpoint.count("stackTrace"),
            if hit_ids == json!([1]) { 1 } else { 2 }
        );
        assert_eq!(endpoint.count("threads"), usize::from(thread_id.is_none()));
        assert_eq!(endpoint.count("continue"), 1);
        assert_eq!(behavior.lock().unwrap().active_source_lines, vec![20]);
        assert!(
            manager
                .list_breakpoints()
                .iter()
                .find(|r| r.id == record.id)
                .unwrap()
                .enabled
        );
        // Unrelated edits must keep the exhausted breakpoint suppressed.
        manager.upsert_source_breakpoint(sample_source_spec(&source, 30));
        let updated_other = manager
            .breakpoint_bindings()
            .into_iter()
            .find(|binding| binding.breakpoint_id == other.id)
            .unwrap();
        assert_eq!(updated_other.bound_line, Some(20));
        assert_eq!(behavior.lock().unwrap().active_source_lines, vec![20, 30]);
        assert!(manager.continue_session(id).unwrap());
        wait_for_session(
            &manager,
            id,
            |s| s.stage == DebugSessionStage::Exited,
            Duration::from_secs(3),
        );
        assert_eq!(endpoint.count("continue"), 2);
        assert_eq!(endpoint.count("setBreakpoints"), 3);
        assert_eq!(behavior.lock().unwrap().loop_remaining, Some(99_998));
        endpoint.join();
    }
}

#[test]
fn equal_exhaustion_resets_on_reenable_edit_and_restart_and_leaves_native_support_unchanged() {
    for native in [false, true] {
        let temp = TempDir::new("equal-lifecycle");
        let workspace = temp.path().join("workspace");
        std::fs::create_dir_all(&workspace).unwrap();
        let source = workspace.join("Program.cs");
        std::fs::write(&source, "class Program {}\n").unwrap();
        let manager = Arc::new(DebugSessionManager::new(
            workspace.to_string_lossy().into_owned(),
            temp.path().join("storage"),
        ));
        let (client, endpoint, behavior) = spawn_mock_bundle();
        let (client_two, endpoint_two, behavior_two) = spawn_mock_bundle();
        for behavior in [&behavior, &behavior_two] {
            let mut state = behavior.lock().unwrap();
            state.stack_file = source.to_string_lossy().into_owned();
            state.caps["supportsHitConditionalBreakpoints"] = json!(native);
        }
        set_launch_queue(&manager, vec![client, client_two]);
        let mut spec = sample_source_spec(&source, 10);
        spec.hit_count_operator = Some(HitCountOperator::Equal);
        spec.hit_count_value = Some(1);
        let record = manager.upsert_source_breakpoint(spec.clone());
        spec.id = Some(record.id.clone());
        let id = manager
            .launch_session(sample_launch_request(&workspace))
            .session_id
            .unwrap();
        wait_for_session(
            &manager,
            id,
            |s| s.stage == DebugSessionStage::Running,
            Duration::from_secs(3),
        );
        for reset in 0..3 {
            endpoint.emit(
                "stopped",
                json!({"reason": "breakpoint", "threadId": 1, "hitBreakpointIds": [1]}),
            );
            wait_for_session(
                &manager,
                id,
                |s| s.stage == DebugSessionStage::Paused,
                Duration::from_secs(3),
            );
            assert_eq!(
                behavior.lock().unwrap().active_source_lines,
                if native { vec![10] } else { vec![] }
            );
            if reset == 0 {
                manager.set_breakpoint_enabled(&record.id, false);
                manager.set_breakpoint_enabled(&record.id, true);
            } else if reset == 1 {
                spec.condition = Some("x > 0".to_string());
                manager.upsert_source_breakpoint(spec.clone());
            } else {
                break;
            }
            assert_eq!(behavior.lock().unwrap().active_source_lines, vec![10]);
            assert!(manager.continue_session(id).unwrap());
        }
        if !native {
            // Run-to-cursor on an exhausted user breakpoint remains a real stop.
            assert!(
                manager
                    .run_to_location(id, source.to_str().unwrap(), 10)
                    .unwrap()
            );
            assert_eq!(behavior.lock().unwrap().active_source_lines, vec![10]);
            emit_stopped(&endpoint, &behavior, "breakpoint", 10);
            let paused = wait_for_session(
                &manager,
                id,
                |s| s.stage == DebugSessionStage::Paused,
                Duration::from_secs(3),
            );
            assert_eq!(paused.stop_reason, Some(DebugStopReason::RunToCursor));
            assert!(behavior.lock().unwrap().active_source_lines.is_empty());
        }
        let restarted = manager.restart_session(id).unwrap().session_id.unwrap();
        wait_for_session(
            &manager,
            restarted,
            |s| s.stage == DebugSessionStage::Running,
            Duration::from_secs(3),
        );
        assert_eq!(behavior_two.lock().unwrap().active_source_lines, vec![10]);
        endpoint_two.emit(
            "stopped",
            json!({"reason": "breakpoint", "threadId": 1, "hitBreakpointIds": [1]}),
        );
        wait_for_session(
            &manager,
            restarted,
            |s| s.stage == DebugSessionStage::Paused,
            Duration::from_secs(3),
        );
        assert_eq!(
            behavior_two.lock().unwrap().active_source_lines,
            if native { vec![10] } else { vec![] }
        );
        assert_eq!(
            endpoint_two.count("setBreakpoints"),
            if native { 1 } else { 2 }
        );
        assert!(manager.stop_session(restarted).unwrap());
        endpoint.join();
        endpoint_two.join();
    }
}

// ---------------------------------------------------------------------------
// Break All while a step runs (#840)
// ---------------------------------------------------------------------------

struct PausedSession {
    _temp: TempDir,
    source: PathBuf,
    manager: Arc<DebugSessionManager>,
    session_id: u64,
    endpoint: MockEndpoint,
    behavior: Arc<Mutex<MockBehavior>>,
}

impl PausedSession {
    fn new(name: &str, spec_hits: Option<u64>) -> Self {
        let temp = TempDir::new(name);
        let workspace = temp.path().join("workspace");
        std::fs::create_dir_all(&workspace).unwrap();
        let source = workspace.join("Program.cs");
        std::fs::write(&source, "class Program {}\n").unwrap();
        let manager = Arc::new(DebugSessionManager::new(
            workspace.to_string_lossy().into_owned(),
            temp.path().join("storage"),
        ));
        let (client, endpoint, behavior) = spawn_mock_bundle();
        behavior.lock().unwrap().stack_file = source.to_string_lossy().into_owned();
        set_launch_queue(&manager, vec![client]);
        if let Some(hits) = spec_hits {
            let mut spec = sample_source_spec(&source, 10);
            spec.hit_count_operator = Some(HitCountOperator::Equal);
            spec.hit_count_value = Some(hits as _);
            manager.upsert_source_breakpoint(spec);
        }
        let result = manager.launch_session(sample_launch_request(&workspace));
        assert!(result.started, "launch failed: {}", result.message);
        let session = Self {
            _temp: temp,
            source,
            manager,
            session_id: result.session_id.unwrap(),
            endpoint,
            behavior,
        };
        session.wait(|snapshot| snapshot.stage == DebugSessionStage::Running);
        if spec_hits.is_none() {
            session.stop("breakpoint", 10);
        }
        session
    }

    fn wait(&self, predicate: impl Fn(&DebugSessionSnapshot) -> bool) -> DebugSessionSnapshot {
        wait_for_session(
            &self.manager,
            self.session_id,
            predicate,
            Duration::from_secs(3),
        )
    }

    fn snapshot(&self) -> DebugSessionSnapshot {
        self.manager.get_session(self.session_id).unwrap().snapshot()
    }

    fn stop(&self, reason: &str, line: i64) -> DebugSessionSnapshot {
        emit_stopped(&self.endpoint, &self.behavior, reason, line);
        self.wait(|snapshot| {
            snapshot.stage == DebugSessionStage::Paused
                && snapshot.current_line == Some(line as u32)
        })
    }

    /// Runs `command` on another thread and returns once the adapter holds it.
    fn send_held(
        &self,
        wire_command: &'static str,
        command: fn(&DebugSessionManager, u64) -> Result<bool, String>,
    ) -> (Value, thread::JoinHandle<Result<bool, String>>) {
        self.behavior.lock().unwrap().hold = vec![wire_command];
        let manager = self.manager.clone();
        let session_id = self.session_id;
        let handle = thread::spawn(move || command(&manager, session_id));
        assert!(wait_until(
            || !self.behavior.lock().unwrap().held.is_empty(),
            Duration::from_secs(3)
        ));
        let request = self.behavior.lock().unwrap().held.pop().unwrap();
        (request, handle)
    }

    fn finish(self) {
        assert!(self.manager.stop_session(self.session_id).unwrap());
        self.endpoint.join();
    }
}

fn stack_frame_json(id: i64, name: &str, path: &Path, line: i64) -> Value {
    json!({
        "id": id,
        "name": name,
        "line": line,
        "column": 1,
        "source": {
            "path": path.to_string_lossy(),
            "name": path.file_name().and_then(|name| name.to_str()).unwrap_or("Program.cs")
        }
    })
}

#[test]
fn run_to_frame_steps_out_to_caller_with_external_frame_in_between() {
    let session = PausedSession::new("run-to-frame-external", None);
    let path = session.source.clone();
    session.behavior.lock().unwrap().stack_frames = Some(vec![
        stack_frame_json(100, "Greeter.Greet()", &path, 11),
        stack_frame_json(101, "System.Linq.Enumerable.MoveNext()", &path, 0),
        stack_frame_json(102, "Program.Main()", &path, 20),
    ]);
    let step_outs = session.endpoint.count("stepOut");
    let continues = session.endpoint.count("continue");
    let breakpoints = session.endpoint.count("setBreakpoints");

    assert!(
        session
            .manager
            .run_to_frame(session.session_id, 102)
            .unwrap()
    );
    assert_eq!(session.endpoint.count("stepOut"), step_outs + 1);
    assert_eq!(session.endpoint.count("continue"), continues);
    assert_eq!(session.endpoint.count("setBreakpoints"), breakpoints);
    let running = session.snapshot();
    assert_eq!(running.stage, DebugSessionStage::Running);
    assert_eq!(running.in_flight_command, None);
    assert_eq!(running.active_step.as_deref(), Some("runToFrame"));

    // Just My Code skips the external frame, so the first stepOut lands in the
    // caller at its original stack height (one remaining frame).
    session.behavior.lock().unwrap().stack_frames = Some(vec![stack_frame_json(
        200,
        "Program.Main()",
        &path,
        20,
    )]);
    let stopped = session.stop("step", 20);
    assert_eq!(stopped.stop_reason, Some(DebugStopReason::RunToCursor));
    assert_eq!(stopped.active_step, None);
    assert_eq!(stopped.active_frame_id, Some(200));
    assert_eq!(
        session.endpoint.count("stepOut"),
        step_outs + 1,
        "skipped external frames must not trigger extra stepOuts"
    );
    assert_eq!(session.endpoint.count("continue"), continues);
    assert_eq!(session.endpoint.count("setBreakpoints"), breakpoints);
    session.finish();
}

#[test]
fn run_to_frame_uses_stack_depth_for_recursive_callers() {
    let session = PausedSession::new("run-to-frame-recursion", None);
    let path = session.source.clone();
    session.behavior.lock().unwrap().stack_frames = Some(vec![
        stack_frame_json(10, "Program.Rec(int)", &path, 30),
        stack_frame_json(11, "Program.Rec(int)", &path, 20),
        stack_frame_json(12, "Program.Rec(int)", &path, 20),
        stack_frame_json(13, "Program.Main()", &path, 10),
    ]);
    assert!(
        session
            .manager
            .run_to_frame(session.session_id, 12)
            .unwrap()
    );
    assert_eq!(session.endpoint.count("stepOut"), 1);
    let running = session.snapshot();
    assert_eq!(running.stage, DebugSessionStage::Running);
    assert_eq!(running.active_step.as_deref(), Some("runToFrame"));
    let generation = running.stop_generation;

    // First stepOut lands in Rec(1), not the selected Rec(2): same method name,
    // but the stack is still one frame taller than the target.
    session.behavior.lock().unwrap().stack_frames = Some(vec![
        stack_frame_json(21, "Program.Rec(int)", &path, 20),
        stack_frame_json(22, "Program.Rec(int)", &path, 20),
        stack_frame_json(23, "Program.Main()", &path, 10),
    ]);
    session.endpoint.emit(
        "stopped",
        json!({"reason": "step", "threadId": 1, "allThreadsStopped": true}),
    );
    assert!(wait_until(
        || session.endpoint.count("stepOut") == 2,
        Duration::from_secs(3)
    ));
    assert!(wait_until(
        || {
            let snapshot = session.snapshot();
            snapshot.stage == DebugSessionStage::Running
                && snapshot.in_flight_command.is_none()
        },
        Duration::from_secs(3)
    ));
    let still_running = session.snapshot();
    assert_eq!(still_running.stage, DebugSessionStage::Running);
    assert_eq!(still_running.stop_reason, None);
    assert_eq!(still_running.stop_generation, generation);
    assert_eq!(still_running.active_step.as_deref(), Some("runToFrame"));

    session.behavior.lock().unwrap().stack_frames = Some(vec![
        stack_frame_json(32, "Program.Rec(int)", &path, 20),
        stack_frame_json(33, "Program.Main()", &path, 10),
    ]);
    let stopped = session.stop("step", 20);
    assert_eq!(stopped.stop_reason, Some(DebugStopReason::RunToCursor));
    assert_eq!(stopped.active_frame_id, Some(32));
    assert_eq!(session.endpoint.count("stepOut"), 2);
    session.finish();
}

#[test]
fn run_to_frame_rejects_top_and_unknown_frames() {
    let session = PausedSession::new("run-to-frame-invalid", None);
    let path = session.source.clone();
    session.behavior.lock().unwrap().stack_frames = Some(vec![
        stack_frame_json(100, "Greeter.Greet()", &path, 11),
        stack_frame_json(101, "Program.Main()", &path, 20),
    ]);
    let step_outs = session.endpoint.count("stepOut");
    let top = session
        .manager
        .run_to_frame(session.session_id, 100)
        .expect_err("top frame must be rejected");
    assert!(top.to_lowercase().contains("top frame"), "{top}");
    let missing = session
        .manager
        .run_to_frame(session.session_id, 999)
        .expect_err("unknown frame must be rejected");
    assert!(missing.contains("999"), "{missing}");
    let synthetic = session
        .manager
        .run_to_frame(session.session_id, -1)
        .expect_err("synthetic external row must be rejected");
    assert!(synthetic.contains("-1"), "{synthetic}");
    assert_eq!(session.endpoint.count("stepOut"), step_outs);
    let paused = session.snapshot();
    assert_eq!(paused.stage, DebugSessionStage::Paused);
    assert_eq!(paused.stop_reason, Some(DebugStopReason::Breakpoint));
    session.finish();
}

#[test]
fn run_to_frame_initial_step_out_rejection_clears_pending() {
    let session = PausedSession::new("run-to-frame-rejected", None);
    let path = session.source.clone();
    session.behavior.lock().unwrap().stack_frames = Some(vec![
        stack_frame_json(100, "Greeter.Greet()", &path, 11),
        stack_frame_json(101, "Program.Main()", &path, 20),
    ]);
    session.behavior.lock().unwrap().hold = vec!["stepOut"];
    let manager = session.manager.clone();
    let session_id = session.session_id;
    let handle = thread::spawn(move || manager.run_to_frame(session_id, 101));
    assert!(wait_until(
        || !session.behavior.lock().unwrap().held.is_empty(),
        Duration::from_secs(3)
    ));
    let request = session.behavior.lock().unwrap().held.pop().unwrap();
    session.endpoint.release(&request, false);
    let error = handle
        .join()
        .unwrap()
        .expect_err("rejected stepOut must fail");
    assert!(error.contains("rejected by test"), "{error}");
    let paused = session.snapshot();
    assert_eq!(paused.stage, DebugSessionStage::Paused);
    assert_eq!(paused.in_flight_command, None);
    assert_eq!(paused.active_step, None);
    assert!(paused.error_message.unwrap_or_default().contains("rejected by test"));

    // A later normal step stop must not be reported as Run to Cursor.
    session.behavior.lock().unwrap().stack_frames = Some(vec![stack_frame_json(
        200,
        "Program.Main()",
        &path,
        20,
    )]);
    assert!(session.manager.step_over(session.session_id).unwrap());
    let stopped = session.stop("step", 20);
    assert_eq!(stopped.stop_reason, Some(DebugStopReason::Step));
    session.finish();
}

#[test]
fn run_to_frame_any_other_stop_or_exit_ends_pending_command() {
    let session = PausedSession::new("run-to-frame-interrupt", None);
    let path = session.source.clone();
    for (index, (reason, expected)) in [
        ("breakpoint", DebugStopReason::Breakpoint),
        ("exception", DebugStopReason::Exception),
        ("pause", DebugStopReason::Pause),
    ]
    .into_iter()
    .enumerate()
    {
        let line = 50 + index as i64;
        session.behavior.lock().unwrap().stack_frames = Some(vec![
            stack_frame_json(200 + index as i64, "Greeter.Greet()", &path, 10 + line),
            stack_frame_json(300 + index as i64, "Program.Main()", &path, line),
        ]);
        let step_outs = session.endpoint.count("stepOut");
        assert!(
            session
                .manager
                .run_to_frame(session.session_id, 300 + index as i64)
                .unwrap(),
            "{reason}"
        );
        assert_eq!(session.endpoint.count("stepOut"), step_outs + 1, "{reason}");
        session.behavior.lock().unwrap().stack_frames = Some(vec![stack_frame_json(
            400 + index as i64,
            "Program.Main()",
            &path,
            line,
        )]);
        let paused = session.stop(reason, line);
        assert_eq!(paused.stop_reason, Some(expected), "{reason}");
        assert_eq!(paused.active_step, None);
        assert_eq!(
            session.endpoint.count("stepOut"),
            step_outs + 1,
            "{reason} must end run-to-frame without stepping again"
        );
    }

    let line = 60;
    session.behavior.lock().unwrap().stack_frames = Some(vec![
        stack_frame_json(500, "Greeter.Greet()", &path, 10),
        stack_frame_json(501, "Program.Main()", &path, line),
    ]);
    let step_outs = session.endpoint.count("stepOut");
    assert!(
        session
            .manager
            .run_to_frame(session.session_id, 501)
            .unwrap()
    );
    assert_eq!(session.endpoint.count("stepOut"), step_outs + 1);
    session.endpoint.emit("exited", json!({"exitCode": 0}));
    let exited = session.wait(|snapshot| snapshot.stage == DebugSessionStage::Exited);
    assert_eq!(exited.active_step, None);
    assert_eq!(
        session.endpoint.count("stepOut"),
        step_outs + 1,
        "exit must end run-to-frame without stepping again"
    );
    session.endpoint.join();
}

#[test]
fn pause_interrupts_every_step_kind_and_run_to_cursor() {
    let session = PausedSession::new("pause-during-step", None);
    let source = session.source.to_string_lossy().into_owned();
    for (index, step) in ["stepOver", "stepIn", "stepOut", "runToLocation"]
        .into_iter()
        .enumerate()
    {
        let id = session.session_id;
        let started = match step {
            "stepOver" => session.manager.step_over(id),
            "stepIn" => session.manager.step_into(id),
            "stepOut" => session.manager.step_out(id),
            _ => session.manager.run_to_location(id, &source, 90),
        };
        assert!(started.unwrap(), "{step}");
        let running = session.snapshot();
        assert_eq!(running.stage, DebugSessionStage::Running);
        assert_eq!(running.in_flight_command, None);
        assert_eq!(running.active_step.as_deref(), Some(step));

        assert!(session.manager.pause_session(id).unwrap(), "{step}");
        let paused = session.stop("pause", 20 + index as i64);
        assert_eq!(paused.stop_reason, Some(DebugStopReason::Pause));
        assert_eq!(paused.active_step, None);
    }
    session.finish();
}

#[test]
fn late_step_rejection_does_not_roll_back_a_newer_stop() {
    let session = PausedSession::new("stop-before-response", None);
    let (request, handle) = session.send_held("next", DebugSessionManager::step_over);
    session.stop("step", 11);
    session.endpoint.release(&request, false);
    assert!(handle.join().unwrap().is_err());

    let paused = session.snapshot();
    assert_eq!(paused.stage, DebugSessionStage::Paused);
    assert_eq!(paused.current_line, Some(11));
    assert_eq!(paused.active_step, None);
    assert_eq!(paused.error_message, None);
    session.finish();
}

#[test]
fn rejected_pause_keeps_whatever_the_step_is_doing() {
    let session = PausedSession::new("pause-rejected", None);
    assert!(session.manager.step_over(session.session_id).unwrap());

    let (request, handle) = session.send_held("pause", DebugSessionManager::pause_session);
    // A second pause is dropped while the first is unanswered.
    assert!(!session.manager.pause_session(session.session_id).unwrap());
    session.endpoint.release(&request, false);
    assert!(handle.join().unwrap().is_err());
    let running = session.snapshot();
    assert_eq!(running.stage, DebugSessionStage::Running);
    assert_eq!(running.active_step.as_deref(), Some("stepOver"));

    let (request, handle) = session.send_held("pause", DebugSessionManager::pause_session);
    session.stop("step", 11);
    session.endpoint.release(&request, false);
    assert!(handle.join().unwrap().is_err());
    let paused = session.snapshot();
    assert_eq!(paused.stage, DebugSessionStage::Paused);
    assert_eq!(paused.current_line, Some(11));
    session.finish();
}

#[test]
fn pending_pause_keeps_a_stop_that_would_auto_resume() {
    let session = PausedSession::new("pause-over-hit-count", Some(2));
    assert!(session.manager.pause_session(session.session_id).unwrap());
    let paused = session.stop("breakpoint", 10);
    assert_eq!(paused.stop_reason, Some(DebugStopReason::Breakpoint));
    assert_eq!(session.endpoint.count("continue"), 0);
    session.finish();
}

// ---------------------------------------------------------------------------
// Application standard input against the real adapter (#542)
// ---------------------------------------------------------------------------

#[test]
fn netcoredbg_real_e2e_two_targets_receive_only_their_own_input() {
    let (Some(major), Some(netcoredbg)) = (dotnet_major_version(), find_bundled_netcoredbg()) else {
        eprintln!("skipping input E2E: dotnet or netcoredbg is not available");
        return;
    };
    let temp = TempDir::new("netcoredbg-input");
    let workspace = temp.path().join("workspace");
    let app_dir = workspace.join("app");
    std::fs::create_dir_all(&app_dir).unwrap();
    let framework = format!("net{major}.0");
    std::fs::write(
        app_dir.join("app.csproj"),
        format!(
            r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><OutputType>Exe</OutputType><TargetFramework>{framework}</TargetFramework></PropertyGroup>
</Project>
"#
        ),
    )
    .unwrap();
    let source = r#"using System;
Console.InputEncoding = System.Text.Encoding.UTF8;
var first = Console.ReadLine();
var blank = Console.ReadLine();
System.IO.File.WriteAllText($"{args[0]}.txt", $"got[{first}] blank[{blank}]");
var last = Console.ReadLine();
System.IO.File.AppendAllText($"{args[0]}.txt", $" last[{last}]");
"#;
    let source_file = app_dir.join("Program.cs");
    std::fs::write(&source_file, source).unwrap();
    let build = Command::new("dotnet")
        .args(["build", "-c", "Debug", "--nologo", "-v:q"])
        .current_dir(&app_dir)
        .output()
        .expect("run dotnet build");
    assert!(build.status.success());
    let program = app_dir.join("bin/Debug").join(&framework).join("app.dll");

    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let capture = EventCapture::new(manager.workspace_path());
    let mut spec = sample_source_spec(&source_file, 6);
    spec.condition = None;
    manager.upsert_source_breakpoint(spec);

    let launch = |argument: &str| {
        let result = manager.launch_session(DebugLaunchRequest {
            project_path: String::new(),
            target_path: String::new(),
            program_path: program.to_string_lossy().into_owned(),
            working_dir: app_dir.to_string_lossy().into_owned(),
            args: vec![argument.to_string()],
            env: Vec::new(),
            configuration: "Debug".to_string(),
            framework: Some(framework.clone()),
            profile_name: None,
            stop_at_entry: false,
            just_my_code: true,
            step_over_properties_and_operators: true,
            hot_reload_enabled: false,
            diagnostic_tools_enabled: false,
            bundled_debugger_dir: netcoredbg
                .parent()
                .map(|dir| dir.to_string_lossy().into_owned()),
            bundled_hot_reload_dir: None,
            application_input: true,
            application_url: None,
            launch_browser: false,
            launch_url: None,
        });
        assert!(result.started, "launch failed: {}", result.message);
        manager
            .get_session(result.session_id.expect("session id"))
            .expect("session")
    };
    let one = launch("one two");
    let two = launch("$HOME");
    let (one_input, two_input) = (one.application_input(), two.application_input());
    use mink_runtime::debug::ApplicationInputState;
    assert_eq!(one_input.state, ApplicationInputState::Available);
    assert_ne!(one_input.process_generation, two_input.process_generation);

    // A line meant for another run, or more than one line, is never written.
    assert!(!one.send_input(two_input.process_generation, "stray").accepted);
    assert!(!one.send_input(one_input.process_generation, "a\nb").accepted);
    assert!(one.send_input(one_input.process_generation, "héllo 🌍").accepted);
    assert!(two.send_input(two_input.process_generation, "second").accepted);
    for (session, input) in [(&one, &one_input), (&two, &two_input)] {
        assert!(session.send_input(input.process_generation, "").accepted);
        let paused = wait_for_session(
            &manager,
            input.session_id,
            |snapshot| snapshot.stage == DebugSessionStage::Paused,
            Duration::from_secs(20),
        );
        assert_eq!(
            paused.current_line,
            Some(6),
            "{paused:?} {:?}",
            capture.snapshots_for(input.session_id)
        );
    }

    manager.stop_session(one_input.session_id).expect("stop");
    let late = one.send_input(one_input.process_generation, "late");
    assert_eq!(late.state, ApplicationInputState::Exited);
    assert_eq!(
        two.application_input().state,
        ApplicationInputState::Available
    );

    manager
        .continue_session(two_input.session_id)
        .expect("continue");
    assert!(two.send_input(two_input.process_generation, "done").accepted);
    wait_for_session(
        &manager,
        two_input.session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Exited,
        Duration::from_secs(20),
    );
    let read = |name: &str| {
        std::fs::read_to_string(app_dir.join(name)).expect(name)
    };
    // The names also prove the shell neither splits nor expands arguments.
    assert_eq!(read("$HOME.txt"), "got[second] blank[] last[done]");
    assert_eq!(read("one two.txt"), "got[héllo 🌍] blank[]");
}

#[test]
fn an_attached_session_has_no_application_input() {
    use mink_runtime::debug::ApplicationInputState;
    let temp = TempDir::new("input-attached");
    let manager = Arc::new(DebugSessionManager::new(
        temp.path().to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let (client, _endpoint, _behavior) = spawn_mock_bundle();
    set_attach_queue(&manager, vec![client]);
    // This test process is a live PID that detaching leaves alone.
    let result = manager.attach_session(DebugAttachRequest {
        pid: std::process::id(),
        process_name: Some("Worker".to_string()),
        just_my_code: true,
        step_over_properties_and_operators: true,
        diagnostic_tools_enabled: false,
        bundled_debugger_dir: None,
    });
    let session = manager
        .get_session(result.session_id.expect("session id"))
        .expect("session");
    let status = session.application_input();
    assert_eq!(status.state, ApplicationInputState::Attached);
    assert_eq!(status.process_generation, 0);
    assert!(!session.send_input(0, "hello").accepted);
    manager
        .detach_session(status.session_id)
        .expect("detach");
}

// ---------------------------------------------------------------------------
// Format specifiers against the real adapter (#826)
// ---------------------------------------------------------------------------

#[test]
fn netcoredbg_real_e2e_format_specifiers() {
    use mink_runtime::debug::SessionDapInspector;
    use mink_runtime::debug::inspection::{
        VariableChangeTracker, VirtualVariableStore, enrich_evaluate_result, evaluate_quick_watch,
        expand_variable_children_enriched,
    };

    let (Some(major), Some(netcoredbg)) = (dotnet_major_version(), find_bundled_netcoredbg()) else {
        eprintln!("skipping format E2E: dotnet or netcoredbg is not available");
        return;
    };
    let temp = TempDir::new("netcoredbg-format");
    let workspace = temp.path().join("workspace");
    let app_dir = workspace.join("app");
    std::fs::create_dir_all(&app_dir).unwrap();
    let framework = format!("net{major}.0");
    std::fs::write(
        app_dir.join("app.csproj"),
        format!(
            r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><OutputType>Exe</OutputType><TargetFramework>{framework}</TargetFramework></PropertyGroup>
</Project>
"#
        ),
    )
    .unwrap();
    let source = r#"using System;
using System.Collections.Generic;
using System.Diagnostics;
var number = -42;
var wide = ulong.MaxValue;
var text = "a\"b";
var list = new List<int> { 10, -1 };
var box = new Box();
Console.WriteLine($"{number}{wide}{text}{list.Count}{box.Hidden}");
[DebuggerTypeProxy(typeof(BoxProxy))]
class Box { public int Hidden = 17; }
class BoxProxy { public BoxProxy(Box box) { } public int Projected => 99; }
"#;
    let source_file = app_dir.join("Program.cs");
    std::fs::write(&source_file, source).unwrap();
    let build = Command::new("dotnet")
        .args(["build", "-c", "Debug", "--nologo", "-v:q"])
        .current_dir(&app_dir)
        .output()
        .expect("run dotnet build");
    assert!(build.status.success());

    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let mut spec = sample_source_spec(&source_file, 9);
    spec.condition = None;
    manager.upsert_source_breakpoint(spec);
    let result = manager.launch_session(DebugLaunchRequest {
        project_path: String::new(),
        target_path: String::new(),
        program_path: app_dir
            .join("bin/Debug")
            .join(&framework)
            .join("app.dll")
            .to_string_lossy()
            .into_owned(),
        working_dir: app_dir.to_string_lossy().into_owned(),
        args: Vec::new(),
        env: Vec::new(),
        configuration: "Debug".to_string(),
        framework: Some(framework.clone()),
        profile_name: None,
        stop_at_entry: false,
        just_my_code: true,
        step_over_properties_and_operators: true,
        hot_reload_enabled: false,
        diagnostic_tools_enabled: false,
        bundled_debugger_dir: netcoredbg
            .parent()
            .map(|dir| dir.to_string_lossy().into_owned()),
        bundled_hot_reload_dir: None,
        application_input: false,
        application_url: None,
        launch_browser: false,
        launch_url: None,
    });
    assert!(result.started, "launch failed: {}", result.message);
    let session_id = result.session_id.expect("session id");
    let paused = wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Paused,
        Duration::from_secs(20),
    );
    let inspector = SessionDapInspector::new(manager.get_session(session_id).expect("session"));
    let (stop, frame) = (paused.stop_generation, paused.active_frame_id.expect("frame"));
    let store = VirtualVariableStore::new();
    let watch = |expression: &str| {
        let mut result = evaluate_quick_watch(session_id, stop, frame, expression, &inspector)
            .expect("current stop");
        enrich_evaluate_result(session_id, stop, &mut result, &store, &inspector);
        result
    };
    let expand = |reference: u64| {
        expand_variable_children_enriched(
            session_id,
            stop,
            reference,
            &[],
            &VariableChangeTracker::new(),
            &store,
            &inspector,
        )
        .expect("expand")
    };
    let names = |nodes: &[mink_runtime::debug::model::DebugVariableNode]| -> Vec<String> {
        nodes.iter().map(|node| node.name.clone()).collect()
    };

    assert_eq!(watch("number,h").value, "0xffffffd6");
    assert_eq!(watch("number,d").value, "-42");
    assert_eq!(watch("number,ac").value, "-42");
    assert_eq!(watch("wide,h").value, "0xffffffffffffffff");
    assert_eq!(watch("text,nq").value, watch("text").value.trim_matches('"'));
    assert!(watch("number,zz").error_message.unwrap().contains("',zz'"));
    assert!(watch("$1").error_message.unwrap().contains("netcoredbg"));
    assert_eq!(watch("number").value, "-42", "formatting changes nothing");

    let hex = expand(watch("list,h").variables_reference);
    assert!(
        hex.iter().any(|node| node.value == "0xffffffff"),
        "{hex:?}"
    );
    let raw = watch("list,raw");
    let members = names(&expand(raw.variables_reference));
    assert!(
        members.iter().any(|name| name == "_items"),
        "raw members: {} {members:?}",
        raw.value
    );
    let members = names(&expand(watch("box,raw").variables_reference));
    assert!(
        members.iter().any(|name| name == "Hidden"),
        "raw members: {members:?}"
    );
    manager.stop_session(session_id).expect("stop");
}

#[test]
fn launch_arguments_apply_profile_application_url_as_aspnetcore_urls_unless_explicit() {
    let temp = TempDir::new("web-application-url");
    let workspace = temp.path().join("workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    let source_file = workspace.join("Program.cs");
    std::fs::write(&source_file, "class Program {}\n").unwrap();

    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let (client, endpoint, behavior) = spawn_mock_bundle();
    behavior.lock().unwrap().stack_file = source_file.to_string_lossy().into_owned();
    set_launch_queue(&manager, vec![client]);
    let mut request = sample_launch_request(&workspace);
    request.application_url = Some("http://localhost:5080;https://localhost:7080".to_string());
    request.launch_browser = true;
    request.launch_url = Some("swagger".to_string());
    let result = manager.launch_session(request);
    assert!(result.started, "launch failed: {}", result.message);
    let session_id = result.session_id.unwrap();
    wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );
    let requests = endpoint.requests();
    let launch_args = &find_request(&requests, "launch")["arguments"];
    assert_eq!(
        launch_args["env"]["ASPNETCORE_URLS"],
        "http://localhost:5080;https://localhost:7080"
    );
    assert_eq!(launch_args["env"]["FOO"], "bar");
    let _ = manager.stop_session(session_id);
    wait_for_session(
        &manager,
        session_id,
        |snapshot| {
            matches!(
                snapshot.stage,
                DebugSessionStage::Exited | DebugSessionStage::Failed
            )
        },
        Duration::from_secs(3),
    );

    let second_manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage-2"),
    ));
    let (second_client, second_endpoint, second_behavior) = spawn_mock_bundle();
    second_behavior.lock().unwrap().stack_file = source_file.to_string_lossy().into_owned();
    set_launch_queue(&second_manager, vec![second_client]);
    let mut request = sample_launch_request(&workspace);
    request.application_url = Some("http://localhost:5080".to_string());
    request.env.push(DebugEnvVar {
        key: "ASPNETCORE_URLS".to_string(),
        value: "http://localhost:9999".to_string(),
    });
    let result = second_manager.launch_session(request);
    assert!(result.started, "launch failed: {}", result.message);
    let second_id = result.session_id.unwrap();
    wait_for_session(
        &second_manager,
        second_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );
    let second_requests = second_endpoint.requests();
    let second_launch_args = &find_request(&second_requests, "launch")["arguments"];
    assert_eq!(
        second_launch_args["env"]["ASPNETCORE_URLS"],
        "http://localhost:9999"
    );
    let _ = second_manager.stop_session(second_id);
}

#[test]
fn exception_capabilities_known_at_running_and_global_category_syncs_global_filter() {
    let temp = TempDir::new("exception-caps-running");
    let workspace = temp.path().join("workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    let source_file = workspace.join("Program.cs");
    std::fs::write(&source_file, "class Program {}\n").unwrap();
    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage"),
    ));
    let (client, endpoint, behavior) = spawn_mock_bundle();
    behavior.lock().unwrap().stack_file = source_file.to_string_lossy().into_owned();
    behavior.lock().unwrap().caps = json!({
        "supportsConfigurationDoneRequest": true,
        "supportsExceptionFilterOptions": false,
        "exceptionBreakpointFilters": [
            {"filter": "user-unhandled", "label": "user-unhandled"},
            {"filter": "all", "label": "all"}
        ]
    });
    set_launch_queue(&manager, vec![client]);
    let result = manager.launch_session(sample_launch_request(&workspace));
    assert!(result.started, "launch failed: {}", result.message);
    let session_id = result.session_id.unwrap();
    wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );
    // Capabilities are known as soon as the session is running, before any pause.
    let known = manager
        .get_session(session_id)
        .unwrap()
        .known_capabilities()
        .expect("capabilities known at running before first pause");
    assert!(!known.supports_exception_filter_options);
    let capabilities = {
        let store = manager.exception_settings();
        let store = store.lock().unwrap();
        store.compute_capabilities(&known)
    };
    assert!(capabilities.is_known);
    assert!(capabilities.supports_thrown);
    assert!(capabilities.supports_user_unhandled);
    assert!(!capabilities.supports_per_type_filters);

    let rules = manager.set_exception_category(
        "Common Language Runtime Exceptions",
        true,
        false,
    );
    assert!(!rules.is_empty());
    assert!(rules
        .iter()
        .all(|rule| rule.break_when_thrown && !rule.break_on_user_unhandled));
    assert!(wait_until(
        || {
            endpoint
                .requests_of("setExceptionBreakpoints")
                .last()
                .is_some_and(|request| {
                    request["arguments"]["filters"]
                        .as_array()
                        .is_some_and(|filters| filters.iter().any(|value| value == "all"))
                })
        },
        Duration::from_secs(3)
    ));
    let latest = endpoint
        .requests_of("setExceptionBreakpoints")
        .last()
        .cloned()
        .unwrap();
    assert!(latest["arguments"]
        .get("filterOptions")
        .and_then(Value::as_array)
        .is_none_or(Vec::is_empty));
    let _ = manager.stop_session(session_id);

    // Unsupported adapter: known capabilities report no exception filters, while
    // saved rules remain editable and persist for later sessions.
    let unsupported_manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("unsupported-storage"),
    ));
    let (unsupported_client, _unsupported_endpoint, unsupported_behavior) = spawn_mock_bundle();
    unsupported_behavior.lock().unwrap().stack_file =
        source_file.to_string_lossy().into_owned();
    unsupported_behavior.lock().unwrap().caps = json!({
        "supportsConfigurationDoneRequest": true
    });
    set_launch_queue(&unsupported_manager, vec![unsupported_client]);
    let result = unsupported_manager.launch_session(sample_launch_request(&workspace));
    assert!(result.started);
    let unsupported_id = result.session_id.unwrap();
    wait_for_session(
        &unsupported_manager,
        unsupported_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );
    let unsupported_caps = unsupported_manager
        .get_session(unsupported_id)
        .unwrap()
        .known_capabilities()
        .expect("unsupported adapter capabilities still known");
    let computed = {
        let store = unsupported_manager.exception_settings();
        let store = store.lock().unwrap();
        store.compute_capabilities(&unsupported_caps)
    };
    assert!(computed.is_known);
    assert!(!computed.supports_thrown);
    assert!(!computed.supports_user_unhandled);
    assert!(!computed.supports_per_type_filters);
    assert!(computed.explanation.to_lowercase().contains("not support"));
    let edited = unsupported_manager
        .set_exception_rule("System.NullReferenceException", true, false)
        .expect("rules remain editable with unsupported adapter");
    assert!(edited.break_when_thrown);
    let _ = unsupported_manager.stop_session(unsupported_id);
}

#[test]
fn persisted_exception_rules_are_applied_to_the_next_launch() {
    let temp = TempDir::new("exception-persist-launch");
    let workspace = temp.path().join("workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    let source_file = workspace.join("Program.cs");
    std::fs::write(&source_file, "class Program {}\n").unwrap();
    let storage = temp.path().join("storage");
    {
        let idle_manager = DebugSessionManager::new(
            workspace.to_string_lossy().into_owned(),
            &storage,
        );
        idle_manager
            .set_exception_rule("System.NullReferenceException", true, false)
            .expect("persist rule while idle");
    }
    let manager = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        &storage,
    ));
    let (client, endpoint, behavior) = spawn_mock_bundle();
    behavior.lock().unwrap().stack_file = source_file.to_string_lossy().into_owned();
    set_launch_queue(&manager, vec![client]);
    let result = manager.launch_session(sample_launch_request(&workspace));
    assert!(result.started);
    let session_id = result.session_id.unwrap();
    wait_for_session(
        &manager,
        session_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );
    assert!(wait_until(
        || {
            endpoint
                .requests_of("setExceptionBreakpoints")
                .last()
                .is_some_and(|request| {
                    request["arguments"]["filterOptions"]
                        .as_array()
                        .is_some_and(|options| {
                            options.iter().any(|option| {
                                option["filterId"] == "all"
                                    && option["condition"] == "System.NullReferenceException"
                            })
                        })
                })
        },
        Duration::from_secs(3)
    ));
    let _ = manager.stop_session(session_id);
}

#[test]
fn session_ids_are_unique_across_managers() {
    let temp = TempDir::new("session-id-unique");
    let workspace = temp.path().join("workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    let source_file = workspace.join("Program.cs");
    std::fs::write(&source_file, "class Program {}\n").unwrap();
    let first = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage-first"),
    ));
    let second = Arc::new(DebugSessionManager::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage-second"),
    ));
    let (first_client, _first_endpoint, first_behavior) = spawn_mock_bundle();
    let (second_client, _second_endpoint, second_behavior) = spawn_mock_bundle();
    let source = source_file.to_string_lossy().into_owned();
    first_behavior.lock().unwrap().stack_file = source.clone();
    second_behavior.lock().unwrap().stack_file = source;
    set_launch_queue(&first, vec![first_client]);
    set_launch_queue(&second, vec![second_client]);

    let first_result = first.launch_session(sample_launch_request(&workspace));
    assert!(first_result.started, "first launch failed: {}", first_result.message);
    let first_id = first_result.session_id.expect("first session id");
    let second_result = second.launch_session(sample_launch_request(&workspace));
    assert!(second_result.started, "second launch failed: {}", second_result.message);
    let second_id = second_result.session_id.expect("second session id");
    assert_ne!(first_id, second_id, "session IDs collide across managers");

    wait_for_session(
        &first,
        first_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );
    wait_for_session(
        &second,
        second_id,
        |snapshot| snapshot.stage == DebugSessionStage::Running,
        Duration::from_secs(3),
    );
    let _ = first.stop_session(first_id);
    let _ = second.stop_session(second_id);
}

#[test]
fn a_bare_adapter_code_is_explained_and_other_errors_are_kept() {
    let (client_reader, mut server_writer) = io::pipe().expect("pipe");
    let (mut server_reader, client_writer) = io::pipe().expect("pipe");
    let client = DapClient::from_streams(client_reader, client_writer);
    let replies = ["error: 0x80070057", "error CS0103: The name 'orders' does not exist"];
    let server = thread::spawn(move || {
        for reply in replies {
            let request = read_frame(&mut server_reader).expect("request");
            write_frame(
                &mut server_writer,
                &json!({
                    "type": "response",
                    "request_seq": request["seq"],
                    "command": request["command"],
                    "success": false,
                    "message": reply,
                }),
                "\r\n\r\n",
            )
            .unwrap();
        }
    });
    let mut messages = Vec::new();
    for _ in 0..replies.len() {
        let error = client
            .request_with_timeout("evaluate", Some(json!({})), Duration::from_secs(5))
            .expect_err("failed reply");
        messages.push(error.to_string());
    }
    server.join().expect("server join");
    assert_eq!(
        messages,
        [
            "Debug adapter request 'evaluate' failed: error: The debugger cannot evaluate this here (0x80070057).",
            "Debug adapter request 'evaluate' failed: error CS0103: The name 'orders' does not exist",
        ]
    );
}
