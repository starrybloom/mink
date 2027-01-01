//! Standalone native fixture, compiled only when policy tests are explicitly run.
use std::fs::OpenOptions;
use std::io::{BufRead, Read, Write};

fn main() {
    let exe = std::env::current_exe().unwrap().canonicalize().unwrap();
    let mut log = OpenOptions::new()
        .create(true)
        .append(true)
        .open(exe.with_extension("log"))
        .unwrap();
    writeln!(
        log,
        "spawn {} {} {:?}",
        exe.display(),
        std::process::id(),
        std::env::args().skip(1).collect::<Vec<_>>()
    )
    .unwrap();
    log.flush().unwrap();
    let mut input = std::io::stdin().lock();
    loop {
        let mut length = 0;
        loop {
            let mut line = String::new();
            if input.read_line(&mut line).unwrap() == 0 {
                return;
            }
            if line == "\r\n" {
                break;
            }
            if let Some(value) = line.strip_prefix("Content-Length:") {
                length = value.trim().parse::<usize>().unwrap();
            }
        }
        let mut body = vec![0; length];
        input.read_exact(&mut body).unwrap();
        let body = String::from_utf8(body).unwrap();
        writeln!(log, "{body}").unwrap();
        log.flush().unwrap();
        if body.contains("textDocument/didOpen") || body.contains("textDocument/didChange") {
            let uri = body.split_once("\"uri\":").unwrap().1.trim_start();
            let uri_end = uri[1..].find('"').unwrap() + 2;
            let uri = &uri[..uri_end];
            let version: String = body
                .split_once("\"version\":")
                .unwrap()
                .1
                .trim_start()
                .chars()
                .take_while(|character| character.is_ascii_digit())
                .collect();
            while exe.with_extension("diagnostic_pause").exists() {
                std::thread::sleep(std::time::Duration::from_millis(5));
            }
            let notification = format!(
                "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{{\"uri\":{uri},\"version\":{version},\"diagnostics\":[]}}}}"
            );
            let mut output = std::io::stdout().lock();
            write!(
                output,
                "Content-Length: {}\r\n\r\n{}",
                notification.len(),
                notification
            )
            .unwrap();
            output.flush().unwrap();
        }
        if body.contains("\"exit\"") {
            return;
        }
        while body.contains("\"id\":") && exe.with_extension("pause").exists() {
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
        if let Some((_, rest)) = body.split_once("\"id\":") {
            let id: String = rest
                .trim_start()
                .chars()
                .take_while(|c| c.is_ascii_digit())
                .collect();
            let result = if body.contains("\"initialize\"") {
                "{\"capabilities\":{\"hoverProvider\":true,\"completionProvider\":{}}}"
            } else {
                "null"
            };
            let response = format!("{{\"jsonrpc\":\"2.0\",\"id\":{id},\"result\":{result}}}");
            let mut output = std::io::stdout().lock();
            write!(
                output,
                "Content-Length: {}\r\n\r\n{}",
                response.len(),
                response
            )
            .unwrap();
            output.flush().unwrap();
        }
    }
}
