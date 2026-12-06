//! The Swift bridge's WebSocket (`dashscope_socket.swift`) as a [`Socket`]:
//! one `URLSessionWebSocketTask` to DashScope's streaming endpoint.

use std::ffi::{CStr, CString, c_char, c_void};
use std::time::Duration;

use super::request::Failure;
use super::run::Socket;

/// How long one send may take before it counts as a timeout.
const SEND_TIMEOUT_MS: u32 = 10_000;

unsafe extern "C" {
    fn hex_fork_dashscope_socket_open(url: *const c_char, key: *const c_char) -> *mut c_void;
    fn hex_fork_dashscope_socket_send(
        socket: *mut c_void,
        bytes: *const u8,
        count: isize,
        binary: bool,
        timeout_ms: u32,
    ) -> i32;
    fn hex_fork_dashscope_socket_receive(
        socket: *mut c_void,
        timeout_ms: u32,
        status: *mut i32,
    ) -> *mut c_char;
    fn hex_fork_dashscope_socket_close(socket: *mut c_void);
    fn hex_fork_dashscope_socket_free(text: *mut c_char);
}

pub(super) struct Bridge(*mut c_void);

// SAFETY: a URLSessionWebSocketTask is used from any thread, and the bridge
// guards its own queue.
unsafe impl Send for Bridge {}
unsafe impl Sync for Bridge {}

/// Opens `wss://{host}/api-ws/v1/inference` with `key`; the handshake runs
/// in the background, and its failure shows on the first send or receive.
pub(super) fn connect(host: &str, key: &str) -> Bridge {
    let url = CString::new(format!("wss://{host}/api-ws/v1/inference")).unwrap_or_default();
    let key = CString::new(key).unwrap_or_default();
    // SAFETY: both strings are NUL-terminated and outlive the call.
    Bridge(unsafe { hex_fork_dashscope_socket_open(url.as_ptr(), key.as_ptr()) })
}

impl Bridge {
    fn send(&self, bytes: &[u8], binary: bool) -> Result<(), Failure> {
        // SAFETY: the handle is open until `drop`, and the bytes outlive the call.
        let status = unsafe {
            hex_fork_dashscope_socket_send(
                self.0,
                bytes.as_ptr(),
                bytes.len() as isize,
                binary,
                SEND_TIMEOUT_MS,
            )
        };
        match status {
            0 => Ok(()),
            status => Err(failure(status)),
        }
    }
}

impl Socket for Bridge {
    fn send_text(&self, text: &str) -> Result<(), Failure> {
        self.send(text.as_bytes(), false)
    }

    fn send_binary(&self, bytes: &[u8]) -> Result<(), Failure> {
        self.send(bytes, true)
    }

    fn receive(&self, timeout: Duration) -> Result<Option<String>, Failure> {
        let mut status = 0;
        let milliseconds = timeout.as_millis().min(u128::from(u32::MAX)) as u32;
        // SAFETY: the handle is open until `drop`, and `status` is a valid slot.
        let text = unsafe { hex_fork_dashscope_socket_receive(self.0, milliseconds, &mut status) };
        if text.is_null() {
            return match status {
                -2 => Ok(None),
                status => Err(failure(status)),
            };
        }
        // SAFETY: the bridge returns a NUL-terminated string it allocated,
        // freed once here.
        let frame = unsafe { CStr::from_ptr(text) }
            .to_string_lossy()
            .into_owned();
        unsafe { hex_fork_dashscope_socket_free(text) };
        Ok(Some(frame))
    }
}

impl Drop for Bridge {
    fn drop(&mut self) {
        // SAFETY: the handle came from `open` and is closed once.
        unsafe { hex_fork_dashscope_socket_close(self.0) };
    }
}

/// What a bridge status means: a refused key or limit, a handshake or
/// connection that failed, or a send that took too long.
fn failure(status: i32) -> Failure {
    match status {
        401 | 403 => Failure::KeyRefused(status as u16),
        429 => Failure::RateLimited,
        -2 => Failure::Timeout,
        -1 => Failure::Network("連線中斷".into()),
        status if status > 0 => Failure::Network(format!("握手失敗（HTTP {status}）")),
        _ => Failure::Network("連線中斷".into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn statuses_read_as_failures() {
        assert_eq!(failure(401), Failure::KeyRefused(401));
        assert_eq!(failure(403), Failure::KeyRefused(403));
        assert_eq!(failure(429), Failure::RateLimited);
        assert_eq!(
            failure(404),
            Failure::Network("握手失敗（HTTP 404）".into())
        );
        assert_eq!(failure(-1), Failure::Network("連線中斷".into()));
        assert_eq!(failure(-2), Failure::Timeout);
    }
}
