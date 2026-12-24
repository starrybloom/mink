use mink_lsp::csharp::capabilities::{
    LSP_METHOD_CANCEL_REQUEST, LSP_METHOD_INITIALIZE, LSP_METHOD_INITIALIZED,
};
use mink_lsp::csharp::protocol::{
    JsonRpc, LspClient, MAX_HEADER_BYTES, Message, ProtocolError, RequestRegistry,
    initialize_sequence, read_frame, read_message, write_message,
};
use serde_json::{Value, json};
use std::io;

#[test]
fn request_round_trips() {
    let mut rpc = JsonRpc::new();
    let msg = rpc.request("textDocument/definition", json!({ "uri": "file:///a.cs" }));
    let mut buf = Vec::new();
    write_message(&mut buf, &msg).unwrap();
    let mut cursor = io::Cursor::new(&buf);
    let read = read_message(&mut cursor).unwrap();
    assert_eq!(read, msg);
}

#[test]
fn notification_and_response_round_trip() {
    let cases = vec![
        Message::Notification {
            method: "textDocument/publishDiagnostics".into(),
            params: json!({ "diagnostics": [] }),
        },
        Message::Response {
            id: 7,
            result: json!({ "value": "x" }),
        },
        Message::Error {
            id: 7,
            code: -32601,
            message: "method not found".into(),
            data: None,
        },
        Message::Error {
            id: 8,
            code: -32802,
            message: "superseded".into(),
            data: Some(json!({ "retriggerRequest": true })),
        },
    ];
    for msg in cases {
        let mut buf = Vec::new();
        write_message(&mut buf, &msg).unwrap();
        let mut cursor = io::Cursor::new(&buf);
        assert_eq!(read_message(&mut cursor).unwrap(), msg);
    }
}

#[test]
fn write_is_protocol_only() {
    let msg = Message::Response {
        id: 1,
        result: json!(null),
    };
    let mut buf = Vec::new();
    write_message(&mut buf, &msg).unwrap();
    let body = serde_json::to_vec(&msg.to_json()).unwrap();
    let expected = format!(
        "Content-Length: {}\r\n\r\n{}",
        body.len(),
        String::from_utf8(body).unwrap()
    );
    assert_eq!(String::from_utf8(buf).unwrap(), expected);
}

#[test]
fn missing_content_length_is_an_error() {
    let mut cursor = io::Cursor::new(b"Other-Header: 1\r\n\r\n{}".to_vec());
    assert!(matches!(
        read_frame(&mut cursor),
        Err(ProtocolError::MissingContentLength)
    ));
}

#[test]
fn unterminated_headers_are_rejected() {
    let mut cursor = io::Cursor::new(b"Content-Length: 0\r\n");
    assert!(read_frame(&mut cursor).is_err());
}

#[test]
fn duplicate_content_lengths_are_rejected() {
    let mut cursor = io::Cursor::new(b"Content-Length: 1\r\nContent-Length: 0\r\n\r\n");
    assert!(read_frame(&mut cursor).is_err());
}

#[test]
fn oversized_frame_is_rejected_before_allocation() {
    let header = format!("Content-Length: {}\r\n\r\n", usize::MAX);
    assert!(matches!(
        read_frame(&mut io::Cursor::new(header)),
        Err(ProtocolError::InvalidContentLength(_))
    ));
}

#[test]
fn oversized_headers_are_rejected() {
    let header = format!("X-Header: {}", "x".repeat(MAX_HEADER_BYTES));
    assert!(matches!(
        read_frame(&mut io::Cursor::new(header)),
        Err(ProtocolError::InvalidMessage(_))
    ));
}

#[test]
fn truncated_body_is_an_error() {
    let input = b"Content-Length: 100\r\n\r\nshort".to_vec();
    let mut cursor = io::Cursor::new(input);
    match read_frame(&mut cursor) {
        Err(ProtocolError::Truncated { expected }) => assert_eq!(expected, 100),
        other => panic!("expected truncation error, got {other:?}"),
    }
}

#[test]
fn multiple_frames_read_in_order() {
    let mut buf = Vec::new();
    write_message(
        &mut buf,
        &Message::Response {
            id: 1,
            result: json!("first"),
        },
    )
    .unwrap();
    write_message(
        &mut buf,
        &Message::Response {
            id: 2,
            result: json!("second"),
        },
    )
    .unwrap();
    let mut cursor = io::Cursor::new(&buf);
    let first = read_message(&mut cursor).unwrap();
    let second = read_message(&mut cursor).unwrap();
    assert_eq!(
        first,
        Message::Response {
            id: 1,
            result: json!("first")
        }
    );
    assert_eq!(
        second,
        Message::Response {
            id: 2,
            result: json!("second")
        }
    );
}

fn owned_matches_borrowed(value: Value) {
    assert_eq!(
        Message::from_json_owned(value.clone()),
        Message::from_json(&value),
        "owned decode diverged for {value}"
    );
}

#[test]
fn owned_decode_matches_borrowed_decode() {
    owned_matches_borrowed(json!({
        "jsonrpc": "2.0",
        "id": 1,
        "result": { "items": [{ "label": "CreateGreeting" }] }
    }));
    owned_matches_borrowed(json!({
        "jsonrpc": "2.0",
        "id": 2,
        "result": null
    }));
    owned_matches_borrowed(json!({
        "jsonrpc": "2.0",
        "id": 3,
        "error": { "code": -32601, "message": "method not found" }
    }));
    owned_matches_borrowed(json!({
        "jsonrpc": "2.0",
        "id": 4,
        "error": {
            "code": -32802,
            "message": "superseded",
            "data": { "retriggerRequest": true }
        }
    }));
    owned_matches_borrowed(json!({
        "jsonrpc": "2.0",
        "id": 5,
        "error": null
    }));
    owned_matches_borrowed(json!({
        "jsonrpc": "2.0",
        "id": 6,
        "method": "textDocument/hover",
        "params": { "position": { "line": 1, "character": 2 } }
    }));
    owned_matches_borrowed(json!({
        "jsonrpc": "2.0",
        "method": "textDocument/publishDiagnostics",
        "params": { "diagnostics": [] }
    }));
}

#[test]
fn owned_decode_rejects_malformed_messages() {
    for invalid in [
        json!(null),
        json!([]),
        json!("text"),
        json!({ "jsonrpc": "2.0" }),
        json!({ "jsonrpc": "2.0", "method": 7 }),
        json!({ "id": "not-an-integer" }),
    ] {
        assert_eq!(Message::from_json_owned(invalid.clone()), None);
        assert_eq!(Message::from_json(&invalid), None);
    }
}

#[test]
fn ids_are_unique_and_increasing() {
    let mut rpc = JsonRpc::new();
    assert_eq!(rpc.next_id(), 1);
    assert_eq!(rpc.next_id(), 2);
    let m = rpc.request("x", json!(null));
    match m {
        Message::Request { id, .. } => assert_eq!(id, 3),
        _ => panic!("expected request"),
    }
}

#[test]
fn cancellation_drops_late_response() {
    let mut reg = RequestRegistry::new();
    reg.register(1);
    assert!(reg.cancel(1), "cancel reports an in-flight request");
    assert!(reg.is_cancelled(1), "late response must be droppable");
    reg.complete(1);
    assert!(!reg.is_cancelled(1));
}

#[test]
fn cancellation_does_not_retain_unknown_or_finished_ids() {
    let mut reg = RequestRegistry::new();
    assert!(!reg.cancel(99));
    assert!(!reg.is_cancelled(99));
    reg.register(1);
    reg.complete(1);
    assert!(!reg.cancel(1));
    assert!(!reg.is_cancelled(1));
}

#[test]
fn client_discards_cancelled_responses_before_clearing_state() {
    let mut bytes = Vec::new();
    write_message(
        &mut bytes,
        &Message::Response {
            id: 1,
            result: json!({ "capabilities": {} }),
        },
    )
    .unwrap();
    let notification = Message::Notification {
        method: "textDocument/publishDiagnostics".into(),
        params: json!({ "uri": "file:///a.cs" }),
    };
    write_message(&mut bytes, &notification).unwrap();

    let mut client = LspClient::new(io::Cursor::new(bytes), Vec::new());
    let id = client.request("initialize", json!(null)).unwrap();
    assert_eq!(id, 1);
    assert!(client.cancel(1).unwrap(), "in-flight request cancels");
    assert!(client.is_cancelled(1));

    assert_eq!(client.poll().unwrap(), notification);
    assert!(!client.is_cancelled(1), "state cleared after discard");
}

#[test]
fn cancel_writes_a_wire_cancel_request() {
    let mut writer = Vec::new();
    let mut client = LspClient::new(io::Cursor::new(Vec::<u8>::new()), &mut writer);
    let id = client
        .request("textDocument/definition", json!({}))
        .unwrap();
    assert!(client.cancel(id).unwrap());

    let mut reader = io::BufReader::new(writer.as_slice());
    let first = read_message(&mut reader).unwrap();
    assert_eq!(
        first,
        Message::Request {
            id,
            method: "textDocument/definition".into(),
            params: json!({}),
        }
    );
    let second = read_message(&mut reader).unwrap();
    assert_eq!(
        second,
        Message::Notification {
            method: LSP_METHOD_CANCEL_REQUEST.into(),
            params: json!({ "id": id }),
        }
    );
}

#[test]
fn cancelling_an_unknown_id_sends_nothing() {
    let mut writer = Vec::new();
    let mut client = LspClient::new(io::Cursor::new(Vec::<u8>::new()), &mut writer);
    assert!(!client.cancel(99).unwrap());
    assert!(writer.is_empty(), "no wire message for an unknown id");
}

#[test]
fn initialize_sequence_skips_leading_notifications() {
    let mut bytes = Vec::new();
    write_message(
        &mut bytes,
        &Message::Notification {
            method: "window/logMessage".into(),
            params: json!({ "message": "warming up" }),
        },
    )
    .unwrap();
    write_message(
        &mut bytes,
        &Message::Response {
            id: 1,
            result: json!({ "capabilities": { "textDocumentSync": 1 } }),
        },
    )
    .unwrap();

    let mut writer = Vec::new();
    let (id, result) = {
        let mut client = LspClient::new(io::Cursor::new(bytes), &mut writer);
        initialize_sequence(&mut client, Some("file:///w"), Some("w")).unwrap()
    };
    assert_eq!(id, 1);
    assert_eq!(result["capabilities"]["textDocumentSync"], 1);

    let mut wire = io::BufReader::new(writer.as_slice());
    match read_message(&mut wire).unwrap() {
        Message::Request { method, .. } => assert_eq!(method, LSP_METHOD_INITIALIZE),
        other => panic!("expected initialize request, got {other:?}"),
    }
    match read_message(&mut wire).unwrap() {
        Message::Notification { method, .. } => assert_eq!(method, LSP_METHOD_INITIALIZED),
        other => panic!("expected initialized notification, got {other:?}"),
    }
}

#[test]
fn initialize_sequence_surfaces_initialize_errors() {
    let mut bytes = Vec::new();
    write_message(
        &mut bytes,
        &Message::Error {
            id: 1,
            code: -32603,
            message: "boom".into(),
            data: None,
        },
    )
    .unwrap();
    let mut writer = Vec::new();
    let mut client = LspClient::new(io::Cursor::new(bytes), &mut writer);
    match initialize_sequence(&mut client, None, None) {
        Err(ProtocolError::ServerError { code, message }) => {
            assert_eq!(code, -32603);
            assert_eq!(message, "boom");
        }
        other => panic!("expected server error, got {other:?}"),
    }
}

#[test]
fn string_id_server_requests_and_responses_round_trip() {
    let raw = json!({
        "jsonrpc": "2.0",
        "id": "ts1",
        "method": "client/registerCapability",
        "params": { "registrations": [] }
    });
    let expected = Message::StringRequest {
        id: "ts1".into(),
        method: "client/registerCapability".into(),
        params: json!({ "registrations": [] }),
    };
    assert_eq!(Message::from_json(&raw), Some(expected.clone()));
    assert_eq!(Message::from_json_owned(raw), Some(expected));

    let resp = Message::StringResponse {
        id: "ts1".into(),
        result: Value::Null,
    };
    assert_eq!(
        resp.to_json(),
        json!({ "jsonrpc": "2.0", "id": "ts1", "result": null })
    );
    let mut buf = Vec::new();
    write_message(&mut buf, &resp).unwrap();
    assert_eq!(read_message(&mut io::Cursor::new(&buf)).unwrap(), resp);

    let err = Message::StringError {
        id: "ts2".into(),
        code: -32601,
        message: "unsupported".into(),
        data: None,
    };
    assert_eq!(
        err.to_json(),
        json!({
            "jsonrpc": "2.0",
            "id": "ts2",
            "error": { "code": -32601, "message": "unsupported" }
        })
    );
    let mut buf = Vec::new();
    write_message(&mut buf, &err).unwrap();
    assert_eq!(read_message(&mut io::Cursor::new(&buf)).unwrap(), err);
}

#[test]
fn null_params_are_omitted_for_shutdown_and_exit() {
    let shutdown = Message::Request {
        id: 42,
        method: "shutdown".into(),
        params: Value::Null,
    };
    let encoded = shutdown.to_json();
    assert!(
        encoded.get("params").is_none(),
        "shutdown must omit params: {encoded}"
    );
    let mut buf = Vec::new();
    write_message(&mut buf, &shutdown).unwrap();
    assert_eq!(read_message(&mut io::Cursor::new(&buf)).unwrap(), shutdown);

    let exit = Message::Notification {
        method: "exit".into(),
        params: Value::Null,
    };
    let encoded_exit = exit.to_json();
    assert!(
        encoded_exit.get("params").is_none(),
        "exit must omit params: {encoded_exit}"
    );
    let mut buf = Vec::new();
    write_message(&mut buf, &exit).unwrap();
    assert_eq!(read_message(&mut io::Cursor::new(&buf)).unwrap(), exit);
}
