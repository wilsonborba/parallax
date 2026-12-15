use std::collections::BTreeMap;
use std::io::{BufRead, Write};
use std::net::{SocketAddr, TcpListener, TcpStream, UdpSocket};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::PathBuf;
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicBool, AtomicU32, AtomicUsize, Ordering},
};
use std::thread;
use std::time::{Duration, Instant};

use crate::capture;
use crate::control::pacing::FramePacer;
use crate::control::protocol::{Frame, MessageType, read_frame, write_frame};
use crate::control::rate_limit::PairingLimiter;
use crate::control::session::{DaemonState, DaemonStatus, Session, StreamCoordinator};
use crate::core::logging;
use crate::display;
use crate::encode;
use crate::net;
use crate::stream;
use crate::stream::secure::VideoSecurity;

const DEFAULT_SOCKET_PATH: &str = "~/.local/share/prlx/prlx.sock";
const SOCKET_ENV_VAR: &str = "PRLX_SOCKET_PATH";
const MAX_STREAMS: u32 = 3;
const PAIRED_IDLE_TIMEOUT: Duration = Duration::from_secs(45);
const MAX_STATUS_CLIENTS: usize = 16;
const MAX_STATUS_LINE_BYTES: usize = 4096;
const STATUS_LINE_TIMEOUT: Duration = Duration::from_secs(15);

#[derive(Debug, Clone)]
pub struct StreamConfig {
    pub display: String,
    pub bind_addr: String,
    pub target_addr: String,
    pub prefer_vaapi: bool,
}

#[derive(Debug, Clone)]
pub struct ControlConfig {
    pub control_bind: String,
    pub pairing_token: String,
    pub stream: StreamConfig,
}

#[derive(Debug)]
struct StreamingHandle {
    stop: Arc<AtomicBool>,
    join: thread::JoinHandle<Result<(), String>>,
}

#[derive(Debug)]
pub struct StreamController {
    slots: Mutex<BTreeMap<u32, StreamSlot>>,
}

#[derive(Debug, Clone)]
struct StreamSlotMeta {
    display: String,
    bind_addr: String,
    target_addr: String,
    prefer_vaapi: bool,
}

#[derive(Debug)]
struct StreamSlot {
    meta: StreamSlotMeta,
    target: Option<String>,
    security: Option<Arc<VideoSecurity>>,
    handle: Option<StreamingHandle>,
    stopping: bool,
    metrics: Arc<StreamMetrics>,
}

impl StreamSlot {
    fn running(&self) -> bool {
        self.handle
            .as_ref()
            .is_some_and(|handle| !handle.join.is_finished())
    }
}

#[derive(Debug, Default)]
struct StreamMetrics {
    width: AtomicU32,
    height: AtomicU32,
    fps_x100: AtomicU32,
    bitrate_kbps: AtomicU32,
    last_error: Mutex<Option<String>>,
}

impl StreamController {
    fn new(config: StreamConfig) -> Self {
        let mut slots = BTreeMap::new();
        for stream_id in 1..=MAX_STREAMS {
            let derived = derive_stream_config(&config, stream_id);
            slots.insert(
                stream_id,
                StreamSlot {
                    meta: StreamSlotMeta {
                        display: derived.display,
                        bind_addr: derived.bind_addr,
                        target_addr: derived.target_addr,
                        prefer_vaapi: derived.prefer_vaapi,
                    },
                    target: None,
                    security: None,
                    handle: None,
                    stopping: false,
                    metrics: Arc::new(StreamMetrics::default()),
                },
            );
        }
        Self {
            slots: Mutex::new(slots),
        }
    }

    fn shutdown(&self) -> Result<(), String> {
        let handles = {
            let mut slots = self
                .slots
                .lock()
                .map_err(|_| "stream lock poisoned".to_string())?;
            let mut handles = Vec::new();
            for slot in slots.values_mut() {
                if let Some(handle) = slot.handle.take() {
                    handles.push(handle);
                }
            }
            handles
        };

        for handle in handles {
            handle.stop.store(true, Ordering::Relaxed);
            handle
                .join
                .join()
                .map_err(|_| "stream thread panicked".to_string())??;
        }

        Ok(())
    }

    fn any_running(&self) -> Result<bool, String> {
        let slots = self
            .slots
            .lock()
            .map_err(|_| "stream lock poisoned".to_string())?;
        Ok(slots.values().any(|slot| slot.running()))
    }
}

impl StreamController {
    fn stop_checked(
        &self,
        stream_id: u32,
        security: Option<&Arc<VideoSecurity>>,
    ) -> Result<(), String> {
        let handle = {
            let mut slots = self
                .slots
                .lock()
                .map_err(|_| "stream lock poisoned".to_string())?;
            let slot = slots.get_mut(&stream_id).ok_or("stream_id not found")?;
            if let Some(security) = security {
                if !slot
                    .security
                    .as_ref()
                    .is_some_and(|owner| Arc::ptr_eq(owner, security))
                {
                    return Err("stream belongs to another control session".to_string());
                }
            }
            if slot.stopping {
                return Err("stream is stopping".to_string());
            }
            let handle = slot.handle.take().ok_or("stream not running")?;
            slot.stopping = true;
            handle
        };
        handle.stop.store(true, Ordering::Relaxed);
        let result = handle
            .join
            .join()
            .map_err(|_| "stream thread panicked".to_string())
            .and_then(|v| v);
        if let Ok(mut slots) = self.slots.lock() {
            if let Some(slot) = slots.get_mut(&stream_id) {
                slot.stopping = false;
            }
        }
        result
    }
}

impl StreamCoordinator for StreamController {
    fn start_stream(&self, stream_id: u32) -> Result<(), String> {
        let mut slots = self
            .slots
            .lock()
            .map_err(|_| "stream lock poisoned".to_string())?;
        let slot = slots
            .get_mut(&stream_id)
            .ok_or_else(|| "stream_id not found".to_string())?;

        if slot.stopping {
            return Err("stream is stopping".to_string());
        }
        if slot.running() {
            return Ok(());
        }

        let target = slot
            .target
            .clone()
            .or_else(|| normalize_target(slot.meta.target_addr.clone()));
        let Some(target_addr) = target else {
            return Err("no target configured; waiting for client".to_string());
        };

        let security = slot
            .security
            .clone()
            .ok_or("authenticated video session required")?;
        let stop = Arc::new(AtomicBool::new(false));
        let thread_stop = Arc::clone(&stop);
        let config = StreamConfig {
            display: slot.meta.display.clone(),
            bind_addr: slot.meta.bind_addr.clone(),
            target_addr,
            prefer_vaapi: slot.meta.prefer_vaapi,
        };
        slot.metrics.fps_x100.store(0, Ordering::Relaxed);
        slot.metrics.bitrate_kbps.store(0, Ordering::Relaxed);
        let metrics = Arc::clone(&slot.metrics);
        if let Ok(mut error) = metrics.last_error.lock() {
            *error = None;
        }

        let (ready_tx, ready_rx) = std::sync::mpsc::channel();
        let join = thread::spawn(move || {
            let result = run_streaming(
                stream_id,
                config,
                thread_stop,
                Arc::clone(&metrics),
                security,
                ready_tx.clone(),
            );
            metrics.fps_x100.store(0, Ordering::Relaxed);
            metrics.bitrate_kbps.store(0, Ordering::Relaxed);
            if let Err(err) = &result {
                let _ = ready_tx.send(Err(err.clone()));
                if let Ok(mut last_error) = metrics.last_error.lock() {
                    *last_error = Some(err.clone());
                }
                logging::error("stream", format!("Stream {stream_id} failed: {err}"));
            }
            result
        });
        slot.handle = Some(StreamingHandle {
            stop: Arc::clone(&stop),
            join,
        });
        match ready_rx.recv_timeout(Duration::from_secs(10)) {
            Ok(Ok(())) => Ok(()),
            Ok(Err(err)) => Err(err),
            Err(_) => {
                stop.store(true, Ordering::Relaxed);
                Err("stream worker did not initialize within 10 seconds".to_string())
            }
        }
    }

    fn stop_stream(&self, stream_id: u32) -> Result<(), String> {
        self.stop_checked(stream_id, None)
    }

    fn stop_owned_stream(
        &self,
        stream_id: u32,
        security: &Arc<VideoSecurity>,
    ) -> Result<(), String> {
        self.stop_checked(stream_id, Some(security))
    }

    fn activate_stream(
        &self,
        stream_id: u32,
        target: Option<String>,
        security: Arc<VideoSecurity>,
    ) -> Result<(), String> {
        let restart = {
            let mut slots = self
                .slots
                .lock()
                .map_err(|_| "stream lock poisoned".to_string())?;
            let slot = slots.get_mut(&stream_id).ok_or("stream_id not found")?;
            if slot.stopping {
                return Err("stream is stopping".to_string());
            }
            if slot
                .security
                .as_ref()
                .is_some_and(|owner| !Arc::ptr_eq(owner, &security))
            {
                return Err("stream belongs to another control session".to_string());
            }
            let changed = slot
                .security
                .as_ref()
                .is_none_or(|old| !Arc::ptr_eq(old, &security))
                || target
                    .as_ref()
                    .is_some_and(|target| slot.target.as_ref() != Some(target));
            if let Some(target) = target {
                slot.target = Some(target);
            }
            slot.security = Some(security);
            changed && slot.running()
        };
        if restart {
            self.stop_stream(stream_id)?;
        }
        Ok(())
    }

    fn release_session(&self, security: &Arc<VideoSecurity>) {
        let ids = match self.slots.lock() {
            Ok(slots) => slots
                .iter()
                .filter_map(|(&id, slot)| {
                    slot.security
                        .as_ref()
                        .filter(|owner| Arc::ptr_eq(owner, security))
                        .map(|_| id)
                })
                .collect::<Vec<_>>(),
            Err(_) => return,
        };
        for id in ids {
            let _ = self.stop_checked(id, Some(security));
            if let Ok(mut slots) = self.slots.lock() {
                if let Some(slot) = slots.get_mut(&id) {
                    if slot
                        .security
                        .as_ref()
                        .is_some_and(|owner| Arc::ptr_eq(owner, security))
                    {
                        slot.security = None;
                        slot.target = None;
                    }
                }
            }
        }
    }

    fn list_streams(&self) -> Result<String, String> {
        let slots = self
            .slots
            .lock()
            .map_err(|_| "config lock poisoned".to_string())?;
        let mut payload = String::from("protocol=2\nstreams:\n");
        for (&stream_id, slot) in slots.iter() {
            let target = slot
                .target
                .clone()
                .unwrap_or_else(|| slot.meta.target_addr.clone());
            let running = slot.running();
            let width = slot.metrics.width.load(Ordering::Relaxed);
            let height = slot.metrics.height.load(Ordering::Relaxed);
            let fps_x100 = slot.metrics.fps_x100.load(Ordering::Relaxed);
            let bitrate_kbps = slot.metrics.bitrate_kbps.load(Ordering::Relaxed);
            let fps = format!("{}.{:02}", fps_x100 / 100, fps_x100 % 100);
            let error = slot
                .metrics
                .last_error
                .lock()
                .ok()
                .and_then(|v| v.clone())
                .unwrap_or_default()
                .replace([',', '\n', '\r'], " ");
            payload.push_str(&format!(
                "{stream_id},{},{},{},{},{},{},{},{},{},{}\n",
                slot.meta.display,
                slot.meta.bind_addr,
                target,
                slot.meta.prefer_vaapi,
                running,
                width,
                height,
                fps,
                bitrate_kbps,
                error
            ));
        }
        Ok(payload)
    }

    fn set_stream_config(
        &self,
        stream_id: u32,
        security: &Arc<VideoSecurity>,
        display: Option<String>,
        bind_addr: Option<String>,
        target_addr: Option<String>,
        prefer_vaapi: Option<bool>,
    ) -> Result<(), String> {
        if let Some(display_id) = display.as_ref() {
            validate_display_id(display_id)?;
        }

        let should_restart;
        let mut changed = false;
        {
            let mut slots = self
                .slots
                .lock()
                .map_err(|_| "config lock poisoned".to_string())?;
            let slot = slots
                .get_mut(&stream_id)
                .ok_or_else(|| "stream_id not found".to_string())?;
            if slot.stopping
                || slot
                    .security
                    .as_ref()
                    .is_some_and(|owner| !Arc::ptr_eq(owner, security))
            {
                return Err("stream belongs to another control session or is stopping".to_string());
            }

            slot.security.get_or_insert_with(|| Arc::clone(security));
            if let Some(v) = display {
                if slot.meta.display != v {
                    slot.meta.display = v;
                    changed = true;
                }
            }
            if let Some(v) = bind_addr {
                if slot.meta.bind_addr != v {
                    slot.meta.bind_addr = v;
                    changed = true;
                }
            }
            if let Some(v) = target_addr {
                if slot.meta.target_addr != v {
                    slot.meta.target_addr = v.clone();
                    slot.target = Some(v);
                    changed = true;
                }
            }
            if let Some(v) = prefer_vaapi {
                if slot.meta.prefer_vaapi != v {
                    slot.meta.prefer_vaapi = v;
                    changed = true;
                }
            }
            should_restart = changed && slot.running();
        }

        if should_restart {
            self.stop_stream(stream_id)?;
            self.start_stream(stream_id)?;
        }

        Ok(())
    }
}

fn derive_stream_config(base: &StreamConfig, stream_id: u32) -> StreamConfig {
    let delta = stream_id.saturating_sub(1);
    // Secondary slots inherit the same X11 root display by default. Clients can
    // later rebind each slot to a physical/virtual monitor id via SetStreamConfig.
    let display = base.display.clone();
    StreamConfig {
        display,
        bind_addr: offset_port(&base.bind_addr, delta),
        target_addr: offset_port(&base.target_addr, delta),
        prefer_vaapi: base.prefer_vaapi,
    }
}

fn normalize_target(target_addr: String) -> Option<String> {
    let trimmed = target_addr.trim();
    if trimmed.is_empty() || trimmed.ends_with(":0") {
        None
    } else {
        Some(target_addr)
    }
}

fn offset_port(addr: &str, delta: u32) -> String {
    if delta == 0 {
        return addr.to_string();
    }
    let Some((host, port)) = split_host_port(addr) else {
        return addr.to_string();
    };
    let Some(offset) = port.checked_add(delta as u16) else {
        return addr.to_string();
    };
    format!("{host}:{offset}")
}

fn split_host_port(addr: &str) -> Option<(&str, u16)> {
    let (host, port_str) = addr.rsplit_once(':')?;
    let port = port_str.parse::<u16>().ok()?;
    Some((host, port))
}

fn validate_display_id(display_id: &str) -> Result<(), String> {
    if display_id.trim().is_empty() {
        return Err("display id is required".to_string());
    }
    // Allow explicit X11 display selectors while still validating monitor ids.
    #[cfg(not(target_os = "macos"))]
    if display_id.starts_with(':') {
        return Ok(());
    }

    let physical = display::list_displays().map_err(|err| err.to_string())?;
    let virtuals = display::list_virtual_displays().map_err(|err| err.to_string())?;
    let physical_match = physical
        .iter()
        .any(|d| d.id == display_id || d.name == display_id);
    let virtual_match = virtuals.iter().any(|d| d.id == display_id && d.enabled);
    if physical_match || virtual_match {
        Ok(())
    } else {
        Err("display_id not found".to_string())
    }
}

pub fn run(config: ControlConfig) -> Result<(), String> {
    let running = Arc::new(AtomicBool::new(true));
    run_with_shutdown(config, running)
}

pub fn run_with_shutdown(config: ControlConfig, running: Arc<AtomicBool>) -> Result<(), String> {
    let listener = TcpListener::bind(&config.control_bind).map_err(|err| {
        format!(
            "Failed to bind control listener {}: {err}",
            config.control_bind
        )
    })?;
    listener
        .set_nonblocking(true)
        .map_err(|err| format!("Failed to set non-blocking mode: {err}"))?;
    let control_addr = listener
        .local_addr()
        .map_err(|err| format!("Failed to read listener addr: {err}"))?;
    logging::info(
        "control",
        format!("Control listener ready on port {}", control_addr.port()),
    );

    let (tls_acceptor, fingerprint) = crate::control::tls::create_identity()?;
    let tls_acceptor = Arc::new(tls_acceptor);
    logging::info(
        "control",
        format!("Host certificate fingerprint: {fingerprint}"),
    );
    let active_connections = Arc::new(AtomicUsize::new(0));
    let pairing_limiter = Arc::new(Mutex::new(PairingLimiter::default()));
    let stream_controller = Arc::new(StreamController::new(config.stream.clone()));
    let pairing_token = resolve_pairing_token(&config.pairing_token);

    let local_ip = resolve_local_ip().unwrap_or_else(|| "127.0.0.1".to_string());
    let mut qr_uri = format!("prlx://{}:{}", local_ip, control_addr.port());
    let mut query_parts = vec![format!("fingerprint={fingerprint}")];
    if let Some(stream_port) = parse_port(&config.stream.target_addr) {
        query_parts.push(format!("streamPort={stream_port}"));
    }
    if !pairing_token.is_empty() {
        query_parts.push(format!("pin={pairing_token}"));
    }
    if !query_parts.is_empty() {
        qr_uri.push('?');
        qr_uri.push_str(&query_parts.join("&"));
    }

    let daemon_status = Arc::new(Mutex::new(DaemonStatus {
        state: DaemonState::Waiting,
        pin: Some(pairing_token.clone()),
        qr_uri: Some(qr_uri),
        authenticated_sessions: 0,
    }));

    // ✅ IMPORTANT: print the resolved socket path so you can verify it matches the UI.
    let socket_path = resolve_socket_path();
    logging::debug("control", "Resolved status socket path");

    let status_stream_controller = Arc::clone(&stream_controller);
    let status_state = Arc::clone(&daemon_status);
    let status_running = Arc::clone(&running);

    let status_listener = bind_status_socket(socket_path)?;
    let version_addr = crate::version_http::start(Arc::clone(&running))?;
    logging::info(
        "version",
        format!("Local version listener bound on {version_addr}"),
    );
    thread::spawn(move || {
        if let Err(err) = run_status_socket(
            status_listener,
            status_stream_controller,
            status_state,
            status_running,
        ) {
            logging::warn("control", format!("Status socket error: {err}"));
        }
    });

    while running.load(Ordering::Relaxed) {
        match listener.accept() {
            Ok((stream, peer_addr)) => {
                if active_connections
                    .fetch_update(Ordering::SeqCst, Ordering::SeqCst, |n| {
                        (n < 16).then_some(n + 1)
                    })
                    .is_err()
                {
                    continue;
                }
                let active_connections = Arc::clone(&active_connections);
                let pairing_limiter = Arc::clone(&pairing_limiter);
                let tls_acceptor = Arc::clone(&tls_acceptor);
                let pairing_token = pairing_token.clone();
                let stream_controller = Arc::clone(&stream_controller);
                let daemon_status = Arc::clone(&daemon_status);
                let default_port = parse_port(&config.stream.target_addr);
                thread::spawn(move || {
                    if let Err(err) = handle_client(
                        stream,
                        tls_acceptor,
                        pairing_token,
                        stream_controller,
                        daemon_status,
                        pairing_limiter,
                        peer_addr,
                        default_port,
                    ) {
                        logging::warn("control", format!("Control session error: {err}"));
                    }
                    active_connections.fetch_sub(1, Ordering::SeqCst);
                });
            }
            Err(err) if err.kind() == std::io::ErrorKind::WouldBlock => {
                thread::sleep(Duration::from_millis(200));
            }
            Err(err) => {
                logging::warn("control", format!("Control accept failed: {err}"));
                thread::sleep(Duration::from_millis(200));
            }
        }
    }

    logging::info("control", "Shutting down control server");
    stream_controller.shutdown()?;
    Ok(())
}

fn handle_client(
    stream: TcpStream,
    tls_acceptor: Arc<openssl::ssl::SslAcceptor>,
    pairing_token: String,
    stream_controller: Arc<StreamController>,
    daemon_status: Arc<Mutex<DaemonStatus>>,
    pairing_limiter: Arc<Mutex<PairingLimiter>>,
    client_addr: SocketAddr,
    default_target_port: Option<u16>,
) -> Result<(), String> {
    // BSD may inherit O_NONBLOCK from the listening socket. OpenSSL's
    // blocking handshake and framed reads require accepted sockets to block.
    stream.set_nonblocking(false).map_err(|e| e.to_string())?;
    stream
        .set_read_timeout(Some(Duration::from_secs(15)))
        .map_err(|e| e.to_string())?;
    stream
        .set_write_timeout(Some(Duration::from_secs(15)))
        .map_err(|e| e.to_string())?;
    // A wall-clock deadline also defeats peers that send one byte per timeout.
    let guard_socket = stream.try_clone().map_err(|e| e.to_string())?;
    let (handshake_done, guard_wait) = std::sync::mpsc::channel::<()>();
    thread::spawn(move || {
        if matches!(
            guard_wait.recv_timeout(Duration::from_secs(20)),
            Err(std::sync::mpsc::RecvTimeoutError::Timeout)
        ) {
            let _ = guard_socket.shutdown(std::net::Shutdown::Both);
        }
    });
    let mut handshake_done = Some(handshake_done);
    let mut stream = tls_acceptor
        .accept(stream)
        .map_err(|_| "TLS handshake failed (incompatible or untrusted peer)".to_string())?;
    logging::debug("control", "TLS session opened");
    let mut session = Session::new(
        pairing_token,
        stream_controller,
        daemon_status,
        client_addr,
        default_target_port,
    );

    loop {
        let frame = match read_frame(&mut stream)? {
            Some(frame) => frame,
            None => {
                logging::debug("control", "Control session closed by peer");
                return Ok(());
            }
        };

        if frame.message_type == MessageType::PairRequest && !session.is_paired() {
            let allowed = pairing_limiter
                .lock()
                .map_err(|_| "pairing limiter unavailable")?
                .allow(client_addr.ip(), Instant::now());
            if !allowed {
                write_frame(
                    &mut stream,
                    &Frame::new(
                        MessageType::PairReject,
                        b"Pairing temporarily rate limited; retry later".to_vec(),
                    ),
                )?;
                logging::warn("control", "Pairing temporarily rate limited");
                return Ok(());
            }
        }
        let responses = session.handle_frame(frame);
        if session.is_paired() {
            if let Some(done) = handshake_done.take() {
                if let Ok(mut limiter) = pairing_limiter.lock() {
                    limiter.success(client_addr.ip());
                }
                let _ = done.send(());
                set_paired_read_timeout(stream.get_ref(), PAIRED_IDLE_TIMEOUT)?;
            }
        }
        let rejected = responses.iter().any(|response| {
            response.message_type == crate::control::protocol::MessageType::PairReject
        });
        for response in responses {
            write_frame(&mut stream, &response)?;
        }
        if rejected {
            return Ok(());
        }
    }
}

fn set_paired_read_timeout(stream: &TcpStream, timeout: Duration) -> Result<(), String> {
    stream
        .set_read_timeout(Some(timeout))
        .map_err(|error| error.to_string())
}

fn run_streaming(
    stream_id: u32,
    config: StreamConfig,
    stop: Arc<AtomicBool>,
    metrics: Arc<StreamMetrics>,
    security: Arc<VideoSecurity>,
    ready: std::sync::mpsc::Sender<Result<(), String>>,
) -> Result<(), String> {
    logging::info(
        "stream",
        format!("Starting streaming pipeline stream_id={stream_id}"),
    );

    let capture = capture::open(&config.display)
        .map_err(|err| format!("Failed to initialize display capture: {err}"))?;

    let encoder = encode::h264::init(encode::h264::H264Config {
        prefer_vaapi: config.prefer_vaapi,
    })
    .map_err(|err| format!("Failed to initialize H.264 encoder: {err}"))?;

    let streamer = stream::udp::init(stream::udp::UdpConfig {
        bind_addr: config.bind_addr.clone(),
        target_addr: config.target_addr.clone(),
        security,
    })
    .map_err(|err| format!("Failed to initialize UDP streamer: {err}"))?;

    logging::info("stream", format!("Pipeline ready stream_id={stream_id}"));

    let mut capture = capture;
    let mut encoder = encoder;
    let mut frame_counter: u64 = 0;
    let mut packet_counter: u64 = 0;
    let mut bytes_counter: u64 = 0;
    let mut window_frames: u64 = 0;
    let mut window_bytes: u64 = 0;
    let mut window_start = Instant::now();
    let mut age_total = Duration::ZERO;
    let mut age_max = Duration::ZERO;
    let mut skipped_slots = 0u64;
    let mut pacer = FramePacer::new(60);

    while !stop.load(Ordering::Relaxed) {
        let delay = pacer.delay(Instant::now());
        if !delay.is_zero() {
            // Keep shutdown responsive without buffering frames while waiting.
            thread::sleep(delay.min(Duration::from_millis(10)));
            continue;
        }
        let captured_at = Instant::now();
        let (pixels, width, height) = capture.next_frame()?;

        let raw_frame =
            encode::h264::RawFrame::new(pixels, width, height, encode::h264::RawPixelFormat::Bgra);
        metrics.width.store(width, Ordering::Relaxed);
        metrics.height.store(height, Ordering::Relaxed);

        let encoded_frame = match encoder.encode_frame(&raw_frame) {
            Ok(frame) => frame,
            Err(error) => {
                return Err(format!("Encode error: {error}"));
            }
        };

        if frame_counter == 0 {
            let _ = ready.send(Ok(()));
        }
        let encoded_size = encoded_frame.data.len() as u64;
        let packets = net::packetize_frame(stream_id, &encoded_frame);
        for packet in &packets {
            if stop.load(Ordering::Relaxed) {
                break;
            }
            if let Err(error) = streamer.send_packet(packet) {
                return Err(format!("UDP send error: {error}"));
            }
        }

        let completed_at = Instant::now();
        let age = completed_at.duration_since(captured_at);
        age_total += age;
        age_max = age_max.max(age);
        skipped_slots += pacer.advance(completed_at);
        frame_counter += 1;
        packet_counter += packets.len() as u64;
        bytes_counter += encoded_size;
        window_frames += 1;
        window_bytes += encoded_size;

        let elapsed = window_start.elapsed();
        if elapsed >= Duration::from_secs(1) {
            let elapsed_secs = elapsed.as_secs_f64().max(0.001);
            let fps_x100 = ((window_frames as f64 * 100.0) / elapsed_secs) as u32;
            let bitrate_kbps = (((window_bytes as f64 * 8.0) / elapsed_secs) / 1000.0) as u32;
            metrics.fps_x100.store(fps_x100, Ordering::Relaxed);
            metrics.bitrate_kbps.store(bitrate_kbps, Ordering::Relaxed);
            logging::info(
                "stream",
                format!(
                    "stream_id={stream_id} fps={:.2} frame_age_avg_ms={:.2} frame_age_max_ms={:.2} skipped_deadlines={skipped_slots}",
                    window_frames as f64 / elapsed_secs,
                    age_total.as_secs_f64() * 1000.0 / window_frames as f64,
                    age_max.as_secs_f64() * 1000.0,
                ),
            );
            age_total = Duration::ZERO;
            age_max = Duration::ZERO;
            skipped_slots = 0;
            window_frames = 0;
            window_bytes = 0;
            window_start = Instant::now();
        }

        if frame_counter % 60 == 0 {
            logging::debug(
                "stream",
                format!(
                    "stream_id={stream_id} frames_sent={frame_counter} packets_sent={packet_counter} bytes_sent={bytes_counter}"
                ),
            );
        }
    }

    metrics.fps_x100.store(0, Ordering::Relaxed);
    metrics.bitrate_kbps.store(0, Ordering::Relaxed);
    logging::info(
        "stream",
        format!("Streaming loop stopped stream_id={stream_id}"),
    );
    Ok(())
}

fn bind_status_socket(path: PathBuf) -> Result<UnixListener, String> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)
            .map_err(|err| format!("Failed to create socket directory {parent:?}: {err}"))?;
    }

    // Refuse to start when another hostd instance is already serving this socket.
    // Only remove the socket file when connection fails and it is clearly stale.
    if path.exists() {
        match UnixStream::connect(&path) {
            Ok(_) => {
                return Err(format!(
                    "Status socket {path:?} is already active (another prlx-hostd instance is running)"
                ));
            }
            Err(err) => match err.kind() {
                std::io::ErrorKind::ConnectionRefused
                | std::io::ErrorKind::NotFound
                | std::io::ErrorKind::AddrNotAvailable => {
                    std::fs::remove_file(&path).map_err(|rm_err| {
                        format!("Failed to remove stale socket {path:?}: {rm_err}")
                    })?;
                }
                _ => {
                    return Err(format!("Failed to check existing socket {path:?}: {err}"));
                }
            },
        }
    }

    let listener = UnixListener::bind(&path)
        .map_err(|err| format!("Failed to bind socket {path:?}: {err}"))?;
    listener
        .set_nonblocking(true)
        .map_err(|err| format!("Failed to set socket non-blocking: {err}"))?;

    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600))
        .map_err(|e| e.to_string())?;
    logging::info("control", "Status socket ready");

    Ok(listener)
}

fn run_status_socket(
    listener: UnixListener,
    stream_controller: Arc<StreamController>,
    daemon_status: Arc<Mutex<DaemonStatus>>,
    running: Arc<AtomicBool>,
) -> Result<(), String> {
    let clients = Arc::new(AtomicUsize::new(0));
    while running.load(Ordering::Relaxed) {
        match listener.accept() {
            Ok((stream, _)) => {
                if clients
                    .fetch_update(Ordering::SeqCst, Ordering::SeqCst, |n| {
                        (n < MAX_STATUS_CLIENTS).then_some(n + 1)
                    })
                    .is_err()
                {
                    continue;
                }
                let clients = Arc::clone(&clients);
                let controller = Arc::clone(&stream_controller);
                let status = Arc::clone(&daemon_status);
                thread::spawn(move || {
                    if let Err(err) = handle_status_client(stream, controller, status) {
                        logging::warn("control", format!("Status client error: {err}"));
                    }
                    clients.fetch_sub(1, Ordering::SeqCst);
                });
            }
            Err(err) if err.kind() == std::io::ErrorKind::WouldBlock => {
                thread::sleep(Duration::from_millis(100));
            }
            Err(err) => return Err(format!("Status accept error: {err}")),
        }
    }
    Ok(())
}

// A per-command wall-clock deadline prevents a client from holding one of the
// bounded status slots by trickling bytes just inside the socket timeout.
fn read_status_line(
    reader: &mut impl BufRead,
    stream: &UnixStream,
    timeout: Duration,
) -> Result<Option<String>, String> {
    let deadline = Instant::now() + timeout;
    let mut line = Vec::new();
    loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err("status command deadline exceeded".into());
        }
        stream
            .set_read_timeout(Some(remaining))
            .map_err(|err| err.to_string())?;
        let bytes = reader.fill_buf().map_err(|err| err.to_string())?;
        if bytes.is_empty() {
            return if line.is_empty() {
                Ok(None)
            } else {
                Err("incomplete status command".into())
            };
        }
        let count = bytes
            .iter()
            .position(|&byte| byte == b'\n')
            .map_or(bytes.len(), |i| i + 1);
        if line.len() + count > MAX_STATUS_LINE_BYTES {
            return Err("invalid or oversized status command".into());
        }
        let complete = bytes[count - 1] == b'\n';
        line.extend_from_slice(&bytes[..count]);
        reader.consume(count);
        if complete {
            return String::from_utf8(line)
                .map(Some)
                .map_err(|_| "invalid status command encoding".into());
        }
    }
}

fn handle_status_client(
    mut stream: UnixStream,
    stream_controller: Arc<StreamController>,
    daemon_status: Arc<Mutex<DaemonStatus>>,
) -> Result<(), String> {
    stream
        .set_nonblocking(false)
        .map_err(|err| err.to_string())?;
    stream
        .set_write_timeout(Some(Duration::from_secs(5)))
        .map_err(|err| err.to_string())?;
    let mut reader = std::io::BufReader::new(stream.try_clone().map_err(|err| err.to_string())?);

    loop {
        let Some(buffer) = read_status_line(&mut reader, &stream, STATUS_LINE_TIMEOUT)? else {
            return Ok(());
        };
        let line = buffer.trim();
        match line {
            "version" => {
                writeln!(stream, "{}", crate::version::json()).map_err(|err| err.to_string())?;
            }
            "status" => {
                sync_status_state_with_streams(&stream_controller, &daemon_status);
                let status = daemon_status
                    .lock()
                    .map_err(|_| "status lock poisoned".to_string())?;
                write_status(&mut stream, &status)?;
            }
            "start" => {
                if let Err(err) = stream_controller.start_stream(1) {
                    logging::warn("control", format!("Status socket start failed: {err}"));
                }
                sync_status_state_with_streams(&stream_controller, &daemon_status);
                let status = daemon_status
                    .lock()
                    .map_err(|_| "status lock poisoned".to_string())?;
                write_status(&mut stream, &status)?;
            }
            l if l.starts_with("start ") => {
                let stream_id = l
                    .strip_prefix("start ")
                    .and_then(|v| v.parse::<u32>().ok())
                    .unwrap_or(1);
                if let Err(err) = stream_controller.start_stream(stream_id) {
                    logging::warn(
                        "control",
                        format!("Status socket start {stream_id} failed: {err}"),
                    );
                }
                sync_status_state_with_streams(&stream_controller, &daemon_status);
                let status = daemon_status
                    .lock()
                    .map_err(|_| "status lock poisoned".to_string())?;
                write_status(&mut stream, &status)?;
            }
            "stop" => {
                if let Err(err) = stream_controller.stop_stream(1) {
                    logging::warn("control", format!("Status socket stop failed: {err}"));
                }
                sync_status_state_with_streams(&stream_controller, &daemon_status);
                let status = daemon_status
                    .lock()
                    .map_err(|_| "status lock poisoned".to_string())?;
                write_status(&mut stream, &status)?;
            }
            l if l.starts_with("stop ") => {
                let stream_id = l
                    .strip_prefix("stop ")
                    .and_then(|v| v.parse::<u32>().ok())
                    .unwrap_or(1);
                if let Err(err) = stream_controller.stop_stream(stream_id) {
                    logging::warn(
                        "control",
                        format!("Status socket stop {stream_id} failed: {err}"),
                    );
                }
                sync_status_state_with_streams(&stream_controller, &daemon_status);
                let status = daemon_status
                    .lock()
                    .map_err(|_| "status lock poisoned".to_string())?;
                write_status(&mut stream, &status)?;
            }
            "streams" => {
                let payload = stream_controller.list_streams()?;
                write_streams(&mut stream, &payload)?;
            }
            _ => {
                sync_status_state_with_streams(&stream_controller, &daemon_status);
                let status = daemon_status
                    .lock()
                    .map_err(|_| "status lock poisoned".to_string())?;
                write_status(&mut stream, &status)?;
            }
        }
    }
}

fn sync_status_state_with_streams(
    stream_controller: &StreamController,
    daemon_status: &Arc<Mutex<DaemonStatus>>,
) {
    let running = match stream_controller.any_running() {
        Ok(v) => v,
        Err(err) => {
            logging::warn(
                "control",
                format!("Failed to inspect running streams: {err}"),
            );
            return;
        }
    };
    if let Ok(mut status) = daemon_status.lock() {
        status.state = if running {
            DaemonState::Streaming
        } else if status.authenticated_sessions > 0 {
            DaemonState::Connected
        } else {
            DaemonState::Waiting
        };
    }
}

fn write_status(stream: &mut UnixStream, status: &DaemonStatus) -> Result<(), String> {
    let state = match status.state {
        DaemonState::Idle => "idle",
        DaemonState::Waiting => "waiting",
        DaemonState::Connected => "connected",
        DaemonState::Streaming => "streaming",
    };

    let mut line = format!("state={state}");
    if let Some(pin) = &status.pin {
        line.push_str(&format!(" pin={pin}"));
    }
    if let Some(qr) = &status.qr_uri {
        line.push_str(&format!(" qr={qr}"));
    }
    line.push('\n');

    stream
        .write_all(line.as_bytes())
        .map_err(|err| format!("Failed to write status: {err}"))?;
    Ok(())
}

fn write_streams(stream: &mut UnixStream, payload: &str) -> Result<(), String> {
    stream
        .write_all(payload.as_bytes())
        .map_err(|err| format!("Failed to write streams payload: {err}"))?;
    if !payload.ends_with('\n') {
        stream
            .write_all(b"\n")
            .map_err(|err| format!("Failed to finalize streams payload: {err}"))?;
    }
    Ok(())
}

fn resolve_pairing_token(value: &str) -> String {
    if value != "auto" {
        return value.to_string();
    }
    let mut rng = rand::thread_rng();
    let pin: u32 = rand::Rng::gen_range(&mut rng, 100_000..=999_999);
    format!("{pin}")
}

fn parse_port(addr: &str) -> Option<u16> {
    addr.rsplit_once(':')
        .and_then(|(_, port)| port.parse().ok())
}

fn resolve_local_ip() -> Option<String> {
    let socket = UdpSocket::bind("0.0.0.0:0").ok()?;
    socket.connect("8.8.8.8:80").ok()?;
    socket.local_addr().ok().map(|addr| addr.ip().to_string())
}

/// Robust home dir: uses HOME, else libc getpwuid fallback.
/// This fixes cases where "~/" would otherwise NOT expand and you end up creating ./~/.local/...
fn home_dir() -> Option<PathBuf> {
    if let Some(home) = std::env::var_os("HOME") {
        if !home.is_empty() {
            return Some(PathBuf::from(home));
        }
    }

    unsafe {
        let uid = libc::getuid();
        let pw = libc::getpwuid(uid);
        if pw.is_null() {
            return None;
        }
        let dir = (*pw).pw_dir;
        if dir.is_null() {
            return None;
        }
        let cstr = std::ffi::CStr::from_ptr(dir);
        Some(PathBuf::from(cstr.to_string_lossy().to_string()))
    }
}

fn expand_socket_path(path: &str) -> PathBuf {
    if let Some(rest) = path.strip_prefix("~/") {
        if let Some(home) = home_dir() {
            return home.join(rest);
        }
        // If HOME can't be resolved, do NOT leave "~" in the path silently.
        // Fall back to /tmp to avoid "invisible" ./~ directory bugs.
        return PathBuf::from("/tmp").join(rest);
    }
    PathBuf::from(path)
}

fn resolve_socket_path() -> PathBuf {
    let candidate =
        std::env::var(SOCKET_ENV_VAR).unwrap_or_else(|_| DEFAULT_SOCKET_PATH.to_string());
    expand_socket_path(&candidate)
}

#[cfg(test)]
mod lifecycle_tests {
    use super::*;

    fn controller() -> StreamController {
        StreamController::new(StreamConfig {
            display: ":invalid".into(),
            bind_addr: "127.0.0.1:0".into(),
            target_addr: "127.0.0.1:5000".into(),
            prefer_vaapi: false,
        })
    }

    fn install_worker(controller: &StreamController, id: u32, owner: Arc<VideoSecurity>) {
        let stop = Arc::new(AtomicBool::new(false));
        let worker_stop = Arc::clone(&stop);
        let join = thread::spawn(move || {
            while !worker_stop.load(Ordering::Relaxed) {
                thread::yield_now();
            }
            Ok(())
        });
        let mut slots = controller.slots.lock().unwrap();
        let slot = slots.get_mut(&id).unwrap();
        slot.security = Some(owner);
        slot.handle = Some(StreamingHandle { stop, join });
    }

    // Model BSD's inherited O_NONBLOCK explicitly so this regression is
    // meaningful on Linux too. The client verifies the real certificate pin.
    #[test]
    fn accepted_nonblocking_control_socket_pairs_and_remains_open() {
        use crate::control::crypto;
        use openssl::hash::MessageDigest;
        use openssl::ssl::{SslConnector, SslMethod, SslVerifyMode};

        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        let addr = listener.local_addr().unwrap();
        let (acceptor, fingerprint) = crate::control::tls::create_identity().unwrap();
        let daemon_status = Arc::new(Mutex::new(DaemonStatus {
            state: DaemonState::Waiting,
            pin: None,
            qr_uri: None,
            authenticated_sessions: 0,
        }));
        let server = thread::spawn(move || {
            let (stream, peer) = loop {
                match listener.accept() {
                    Ok(value) => break value,
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                        thread::sleep(Duration::from_millis(5));
                    }
                    Err(e) => panic!("accept failed: {e}"),
                }
            };
            stream.set_nonblocking(true).unwrap();
            handle_client(
                stream,
                Arc::new(acceptor),
                "test-pairing-token".to_string(),
                Arc::new(controller()),
                daemon_status,
                Arc::new(Mutex::new(PairingLimiter::default())),
                peer,
                Some(5000),
            )
        });

        let mut connector = SslConnector::builder(SslMethod::tls_client()).unwrap();
        connector.set_verify_callback(SslVerifyMode::PEER, move |_verified, context| {
            context.error_depth() == 0
                && context.current_cert().is_some_and(|certificate| {
                    certificate
                        .digest(MessageDigest::sha256())
                        .is_ok_and(|digest| {
                            digest
                                .iter()
                                .map(|b| format!("{b:02x}"))
                                .collect::<String>()
                                == fingerprint
                        })
                })
        });
        let raw = TcpStream::connect(addr).unwrap();
        raw.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        raw.set_write_timeout(Some(Duration::from_secs(5))).unwrap();
        let mut client = connector
            .build()
            .configure()
            .unwrap()
            .verify_hostname(false)
            .connect("parallax", raw)
            .expect("pinned TLS handshake");
        thread::sleep(Duration::from_millis(200));
        write_frame(
            &mut client,
            &Frame::new(MessageType::Hello, b"secure=2".to_vec()),
        )
        .unwrap();
        let hello = read_frame(&mut client).unwrap().expect("HelloAck");
        assert_eq!(hello.message_type, MessageType::HelloAck);
        assert_eq!(hello.payload, b"secure=2");
        write_frame(
            &mut client,
            &Frame::new(
                MessageType::PairRequest,
                b"test-pairing-token|5000".to_vec(),
            ),
        )
        .unwrap();
        let challenge = read_frame(&mut client).unwrap().expect("auth challenge");
        assert_eq!(challenge.message_type, MessageType::AuthChallenge);
        let master = crypto::derive_master_key("test-pairing-token");
        let session_key = crypto::derive_session_key(&master, &challenge.payload);
        let response = crypto::hmac_sha256(&session_key, &challenge.payload);
        write_frame(
            &mut client,
            &Frame::new(MessageType::AuthResponse, response),
        )
        .unwrap();
        let accepted = read_frame(&mut client).unwrap().expect("pair accept");
        assert_eq!(accepted.message_type, MessageType::PairAccept);
        assert_eq!(accepted.payload.len(), 32);
        // Exercise the real 20-second handshake watchdog and the paired
        // idle timeout while sending heartbeats on a long-lived connection.
        for _ in 0..2 {
            thread::sleep(Duration::from_millis(10_500));
            write_frame(&mut client, &Frame::new(MessageType::Ping, Vec::new())).unwrap();
            assert_eq!(
                read_frame(&mut client).unwrap().unwrap().message_type,
                MessageType::Pong
            );
        }
        drop(client);
        assert!(server.join().unwrap().is_ok());
    }

    #[test]
    fn accepted_nonblocking_status_socket_handles_delayed_commands() {
        use std::io::{BufRead, BufReader, Write};
        let (mut client, server_stream) = UnixStream::pair().unwrap();
        server_stream.set_nonblocking(true).unwrap();
        client
            .set_read_timeout(Some(Duration::from_secs(3)))
            .unwrap();
        let status = Arc::new(Mutex::new(DaemonStatus {
            state: DaemonState::Waiting,
            pin: None,
            qr_uri: None,
            authenticated_sessions: 0,
        }));
        let worker = thread::spawn(move || {
            handle_status_client(server_stream, Arc::new(controller()), status)
        });
        let mut reader = BufReader::new(client.try_clone().unwrap());
        for _ in 0..2 {
            thread::sleep(Duration::from_millis(150));
            client.write_all(b"status\n").unwrap();
            let mut line = String::new();
            reader.read_line(&mut line).unwrap();
            assert!(line.starts_with("state="));
        }
        drop(reader);
        drop(client);
        assert!(worker.join().unwrap().is_ok());
    }

    #[test]
    fn status_socket_rejects_oversized_command() {
        let (mut client, server_stream) = UnixStream::pair().unwrap();
        server_stream.set_nonblocking(true).unwrap();
        let status = Arc::new(Mutex::new(DaemonStatus {
            state: DaemonState::Waiting,
            pin: None,
            qr_uri: None,
            authenticated_sessions: 0,
        }));
        let worker = thread::spawn(move || {
            handle_status_client(server_stream, Arc::new(controller()), status)
        });
        client
            .write_all(&vec![b'x'; MAX_STATUS_LINE_BYTES + 1])
            .unwrap();
        assert!(worker.join().unwrap().unwrap_err().contains("oversized"));
    }

    #[test]
    fn status_command_has_a_wall_clock_deadline() {
        let (mut client, server) = UnixStream::pair().unwrap();
        let socket = server.try_clone().unwrap();
        // Queue a byte before starting the deadline so scheduler delays cannot
        // make the first write race with the server closing the socket.
        client.write_all(b"x").unwrap();
        let started = Instant::now();
        let worker = thread::spawn(move || {
            let mut reader = std::io::BufReader::new(server);
            read_status_line(&mut reader, &socket, Duration::from_millis(250))
        });
        // The peer may close between writes as soon as the deadline expires.
        for _ in 0..4 {
            thread::sleep(Duration::from_millis(75));
            if client.write_all(b"x").is_err() {
                break;
            }
        }
        assert!(worker.join().unwrap().is_err());
        assert!(started.elapsed() < Duration::from_secs(5));
    }

    #[test]
    fn paired_connection_times_out_when_peer_is_silent() {
        use std::io::Read;
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let _client = TcpStream::connect(listener.local_addr().unwrap()).unwrap();
        let (mut server, _) = listener.accept().unwrap();
        set_paired_read_timeout(&server, Duration::from_millis(25)).unwrap();
        let error = server.read(&mut [0u8; 1]).unwrap_err();
        assert!(matches!(
            error.kind(),
            std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
        ));
    }

    #[test]
    fn status_poll_tracks_authentication_and_live_workers() {
        let controller = controller();
        let status = Arc::new(Mutex::new(DaemonStatus {
            state: DaemonState::Waiting,
            pin: None,
            qr_uri: None,
            authenticated_sessions: 0,
        }));
        sync_status_state_with_streams(&controller, &status);
        assert_eq!(status.lock().unwrap().state, DaemonState::Waiting);
        status.lock().unwrap().authenticated_sessions = 2;
        sync_status_state_with_streams(&controller, &status);
        assert_eq!(status.lock().unwrap().state, DaemonState::Connected);
        let owner = Arc::new(VideoSecurity::new([1; 32]));
        install_worker(&controller, 1, Arc::clone(&owner));
        sync_status_state_with_streams(&controller, &status);
        assert_eq!(status.lock().unwrap().state, DaemonState::Streaming);
        controller.release_session(&owner);
        status.lock().unwrap().authenticated_sessions = 1;
        sync_status_state_with_streams(&controller, &status);
        assert_eq!(status.lock().unwrap().state, DaemonState::Connected);
        status.lock().unwrap().authenticated_sessions = 0;
        sync_status_state_with_streams(&controller, &status);
        assert_eq!(status.lock().unwrap().state, DaemonState::Waiting);
    }

    #[test]
    fn reservation_prevents_concurrent_owner_takeover_and_reconfiguration() {
        let controller = controller();
        let first = Arc::new(VideoSecurity::new([1; 32]));
        let second = Arc::new(VideoSecurity::new([2; 32]));
        controller
            .activate_stream(1, None, Arc::clone(&first))
            .unwrap();
        assert!(
            controller
                .activate_stream(1, None, Arc::clone(&second))
                .is_err()
        );
        assert!(
            controller
                .set_stream_config(1, &second, None, None, Some("127.0.0.1:6000".into()), None)
                .is_err()
        );
        controller.release_session(&first);
        controller
            .activate_stream(1, None, Arc::clone(&second))
            .unwrap();
        controller.release_session(&second);
    }

    #[test]
    fn last_worker_error_is_visible_in_stream_status() {
        let controller = controller();
        let slots = controller.slots.lock().unwrap();
        *slots[&1].metrics.last_error.lock().unwrap() = Some("capture failed".into());
        drop(slots);
        assert!(
            controller
                .list_streams()
                .unwrap()
                .contains("capture failed")
        );
    }

    #[test]
    fn disconnect_and_stop_only_affect_owned_workers() {
        let controller = controller();
        let first = Arc::new(VideoSecurity::new([1; 32]));
        let second = Arc::new(VideoSecurity::new([2; 32]));
        let observer = Arc::new(VideoSecurity::new([3; 32]));
        install_worker(&controller, 1, Arc::clone(&first));
        install_worker(&controller, 2, Arc::clone(&second));
        controller.release_session(&observer);
        assert!(controller.stop_owned_stream(1, &second).is_err());
        controller.release_session(&first);
        let slots = controller.slots.lock().unwrap();
        assert!(!slots.get(&1).unwrap().running());
        assert!(slots.get(&2).unwrap().running());
        drop(slots);
        controller.release_session(&second);
    }
}
