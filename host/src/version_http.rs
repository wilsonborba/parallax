//! Loopback-only, read-only version discovery for the locally installed host.
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::sync::{
    Arc,
    atomic::{AtomicBool, AtomicUsize, Ordering},
};
use std::time::{Duration, Instant};

const DEFAULT_ADDR: &str = "127.0.0.1:47831";
const MAX_CLIENTS: usize = 8;

pub fn start(running: Arc<AtomicBool>) -> Result<SocketAddr, String> {
    let raw = std::env::var("PARALLAX_VERSION_ADDR").unwrap_or_else(|_| DEFAULT_ADDR.to_string());
    let addr: SocketAddr = raw.parse().map_err(|_| "Invalid PARALLAX_VERSION_ADDR")?;
    start_at(addr, running)
}

fn start_at(addr: SocketAddr, running: Arc<AtomicBool>) -> Result<SocketAddr, String> {
    if !addr.ip().is_loopback() {
        return Err("PARALLAX_VERSION_ADDR must be a loopback address".into());
    }
    let listener = TcpListener::bind(addr)
        .map_err(|err| format!("Cannot bind local version listener: {err}"))?;
    let addr = listener.local_addr().map_err(|err| err.to_string())?;
    listener
        .set_nonblocking(true)
        .map_err(|err| err.to_string())?;
    std::thread::spawn(move || {
        let clients = Arc::new(AtomicUsize::new(0));
        while running.load(Ordering::Relaxed) {
            match listener.accept() {
                Ok((stream, _)) => {
                    if clients
                        .fetch_update(Ordering::SeqCst, Ordering::SeqCst, |n| {
                            (n < MAX_CLIENTS).then_some(n + 1)
                        })
                        .is_err()
                    {
                        continue;
                    }
                    let clients = Arc::clone(&clients);
                    std::thread::spawn(move || {
                        handle(stream);
                        clients.fetch_sub(1, Ordering::SeqCst);
                    });
                }
                Err(err) if err.kind() == std::io::ErrorKind::WouldBlock => {
                    std::thread::sleep(Duration::from_millis(50))
                }
                Err(_) => break,
            }
        }
    });
    Ok(addr)
}

fn configure_accepted_stream(stream: &TcpStream) -> std::io::Result<()> {
    stream.set_nonblocking(false)?;
    stream.set_read_timeout(Some(Duration::from_millis(200)))?;
    stream.set_write_timeout(Some(Duration::from_secs(1)))
}

fn handle(mut stream: TcpStream) {
    if configure_accepted_stream(&stream).is_err() {
        return;
    }
    let deadline = Instant::now() + Duration::from_secs(1);
    let mut request = [0u8; 2048];
    let mut used = 0;
    while used < request.len() && Instant::now() < deadline {
        match stream.read(&mut request[used..]) {
            Ok(0) => break,
            Ok(n) => {
                used += n;
                if request[..used].windows(2).any(|w| w == b"\r\n") {
                    break;
                }
            }
            Err(e)
                if matches!(
                    e.kind(),
                    std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                ) =>
            {
                continue;
            }
            Err(_) => break,
        }
    }
    let line = request[..used]
        .split(|b| *b == b'\n')
        .next()
        .unwrap_or_default();
    let valid = line == b"GET /version HTTP/1.1\r" || line == b"GET /version HTTP/1.0\r";
    let (status, body) = if valid {
        ("200 OK", crate::version::discovery_json())
    } else {
        ("404 Not Found", "{\"error\":\"not found\"}".to_string())
    };
    let _ = write!(
        stream,
        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nCache-Control: no-store\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    );
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn accepted_nonblocking_socket_uses_bounded_blocking_reads() {
        use std::os::fd::AsRawFd;
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        let mut client = TcpStream::connect(listener.local_addr().unwrap()).unwrap();
        client
            .set_read_timeout(Some(Duration::from_secs(3)))
            .unwrap();
        let (server, _) = loop {
            match listener.accept() {
                Ok(value) => break value,
                Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => std::thread::yield_now(),
                Err(e) => panic!("accept failed: {e}"),
            }
        };
        server.set_nonblocking(true).unwrap();
        configure_accepted_stream(&server).unwrap();
        let flags = unsafe { libc::fcntl(server.as_raw_fd(), libc::F_GETFL) };
        assert_ne!(flags, -1);
        assert_eq!(flags & libc::O_NONBLOCK, 0);
        let worker = std::thread::spawn(move || handle(server));
        std::thread::sleep(Duration::from_millis(100));
        client
            .write_all(b"GET /version HTTP/1.1\r\nHost: localhost\r\n\r\n")
            .unwrap();
        let mut response = String::new();
        client.read_to_string(&mut response).unwrap();
        assert!(response.starts_with("HTTP/1.1 200 OK\r\n"));
        worker.join().unwrap();
    }

    #[test]
    fn serves_version_only_on_loopback() {
        let running = Arc::new(AtomicBool::new(true));
        assert!(start_at("0.0.0.0:0".parse().unwrap(), Arc::clone(&running)).is_err());
        let addr = start_at("127.0.0.1:0".parse().unwrap(), Arc::clone(&running)).unwrap();
        let mut stream = TcpStream::connect(addr).unwrap();
        stream
            .write_all(b"GET /version HTTP/1.1\r\nHost: localhost\r\n\r\n")
            .unwrap();
        let mut response = String::new();
        stream.read_to_string(&mut response).unwrap();
        assert!(response.starts_with("HTTP/1.1 200 OK\r\n"));
        assert!(response.contains("\"code\":\"version_retrieved\""));
        assert!(response.contains("\"app_id\":\"parallax\""));
        assert!(response.contains(&format!("\"version\":\"{}\"", crate::version::VERSION)));
        running.store(false, Ordering::Relaxed);
    }
}
