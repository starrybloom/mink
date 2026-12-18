//! JSON-RPC message shapes and (de)serialization.

use serde_json::{Value, json};

#[derive(Debug, Clone, PartialEq)]
pub enum Message {
    Request {
        id: i64,
        method: String,
        params: Value,
    },
    Response {
        id: i64,
        result: Value,
    },
    Error {
        id: i64,
        code: i64,
        message: String,
        /// Optional structured error payload (e.g. pull-diagnostic retry hints).
        data: Option<Value>,
    },
    Notification {
        method: String,
        params: Value,
    },
}

impl Message {
    pub fn to_json(&self) -> Value {
        match self {
            Message::Request { id, method, params } => {
                json!({ "jsonrpc": "2.0", "id": id, "method": method, "params": params })
            }
            Message::Response { id, result } => {
                json!({ "jsonrpc": "2.0", "id": id, "result": result })
            }
            Message::Error {
                id,
                code,
                message,
                data,
            } => {
                let mut error = json!({ "code": code, "message": message });
                if let Some(data) = data {
                    error["data"] = data.clone();
                }
                json!({ "jsonrpc": "2.0", "id": id, "error": error })
            }
            Message::Notification { method, params } => {
                json!({ "jsonrpc": "2.0", "method": method, "params": params })
            }
        }
    }

    pub fn from_json(value: &Value) -> Option<Message> {
        let obj = value.as_object()?;
        let id = obj.get("id").and_then(Value::as_i64);
        if let Some(id) = id {
            if obj.contains_key("result") {
                return Some(Message::Response {
                    id,
                    result: obj.get("result").cloned().unwrap_or(Value::Null),
                });
            }
            if let Some(err) = obj.get("error") {
                let code = err.get("code").and_then(Value::as_i64).unwrap_or(0);
                let message = err
                    .get("message")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string();
                return Some(Message::Error {
                    id,
                    code,
                    message,
                    data: err.get("data").cloned(),
                });
            }
            let method = obj.get("method").and_then(Value::as_str)?.to_string();
            return Some(Message::Request {
                id,
                method,
                params: obj.get("params").cloned().unwrap_or(Value::Null),
            });
        }
        let method = obj.get("method").and_then(Value::as_str)?.to_string();
        Some(Message::Notification {
            method,
            params: obj.get("params").cloned().unwrap_or(Value::Null),
        })
    }

    /// Owned counterpart of [`Message::from_json`]. Large result, params and
    /// error payloads are moved out of the object with `Value::remove`, so a
    /// completion frame with thousands of items is never deep-cloned while
    /// decoding.
    pub fn from_json_owned(value: Value) -> Option<Message> {
        let Value::Object(mut obj) = value else {
            return None;
        };
        let id = obj.remove("id").and_then(|id| id.as_i64());
        if let Some(id) = id {
            if let Some(result) = obj.remove("result") {
                return Some(Message::Response { id, result });
            }
            if let Some(error) = obj.remove("error") {
                let (code, message, data) = match error {
                    Value::Object(mut error) => (
                        error.remove("code").and_then(|code| code.as_i64()),
                        error.remove("message").and_then(|message| match message {
                            Value::String(message) => Some(message),
                            _ => None,
                        }),
                        error.remove("data"),
                    ),
                    _ => (None, None, None),
                };
                return Some(Message::Error {
                    id,
                    code: code.unwrap_or(0),
                    message: message.unwrap_or_default(),
                    data,
                });
            }
            let method = obj.remove("method").and_then(|method| match method {
                Value::String(method) => Some(method),
                _ => None,
            })?;
            return Some(Message::Request {
                id,
                method,
                params: obj.remove("params").unwrap_or(Value::Null),
            });
        }
        let method = obj.remove("method").and_then(|method| match method {
            Value::String(method) => Some(method),
            _ => None,
        })?;
        Some(Message::Notification {
            method,
            params: obj.remove("params").unwrap_or(Value::Null),
        })
    }
}
