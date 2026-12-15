use std::collections::VecDeque;
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::sync::mpsc::{Receiver, TryRecvError};
use std::time::{Duration, Instant};

use eframe::egui::{
    self, Color32, FontData, FontDefinitions, FontFamily, RichText, Stroke, TextureHandle, Vec2,
};
use host::core::logging;
use host::display::DisplayInfo;

use crate::daemon::{DaemonCommand, DaemonEvent, DaemonHandle, DaemonStatus, UiState};
use crate::localization::Language;
use crate::palette::UiPalette;
use crate::qr::qr_to_image;

const MAX_LOG_LINES: usize = 400;

pub(crate) struct HostUiApp {
    daemon: DaemonHandle,
    status: DaemonStatus,
    last_error: Option<String>,
    last_warning: Option<String>,
    qr_texture: Option<TextureHandle>,
    qr_payload: Option<String>,
    logo: Option<TextureHandle>,
    show_qr: bool,
    shutdown_rx: Receiver<()>,
    shutdown_initiated: bool,
    dark_mode: bool,
    visuals_mode: Option<bool>,
    language: Language,
    show_logs: bool,
    show_details: bool,
    show_full_fingerprint: bool,
    logs: VecDeque<String>,
    show_debug_logs: bool,
    show_info_logs: bool,
    show_warn_logs: bool,
    show_error_logs: bool,
    monitors: Vec<DisplayInfo>,
    socket_path: PathBuf,
    streams: Vec<MonitorStream>,
    streams_rx: Option<Receiver<Vec<MonitorStream>>>,
    last_stream_poll: Instant,
}

impl HostUiApp {
    pub(crate) fn new(
        cc: &eframe::CreationContext<'_>,
        socket_path: PathBuf,
        shutdown_rx: Receiver<()>,
    ) -> Self {
        install_fonts(&cc.egui_ctx);
        let logo = image::load_from_memory(include_bytes!(
            "../../presentation/assets/parallax-logo.png"
        ))
        .ok()
        .map(|img| {
            let img = img.to_rgba8();
            let size = [img.width() as usize, img.height() as usize];
            let image = egui::ColorImage::from_rgba_unmultiplied(size, img.as_raw());
            cc.egui_ctx
                .load_texture("parallax-logo", image, egui::TextureOptions::LINEAR)
        });
        let daemon = DaemonHandle::new(socket_path.clone());
        daemon.send(DaemonCommand::Refresh);
        Self {
            daemon,
            status: DaemonStatus::default(),
            last_error: None,
            last_warning: None,
            qr_texture: None,
            qr_payload: None,
            logo,
            show_qr: false,
            shutdown_rx,
            shutdown_initiated: false,
            dark_mode: false,
            visuals_mode: None,
            language: Language::load(),
            show_logs: false,
            show_details: false,
            show_full_fingerprint: false,
            logs: VecDeque::with_capacity(MAX_LOG_LINES),
            show_debug_logs: true,
            show_info_logs: true,
            show_warn_logs: true,
            show_error_logs: true,
            monitors: host::display::list_displays().unwrap_or_default(),
            socket_path,
            streams: Vec::new(),
            streams_rx: None,
            last_stream_poll: Instant::now() - Duration::from_secs(5),
        }
    }

    fn push_log(&mut self, source: &str, level: &str, message: impl Into<String>) {
        if self.logs.len() >= MAX_LOG_LINES {
            self.logs.pop_front();
        }
        self.logs
            .push_back(format!("[{source}][{level}] {}", message.into()));
    }

    fn apply_visuals(&mut self, ctx: &egui::Context, p: &UiPalette) {
        if self.visuals_mode == Some(self.dark_mode) {
            return;
        }
        self.visuals_mode = Some(self.dark_mode);
        let mut v = if self.dark_mode {
            egui::Visuals::dark()
        } else {
            egui::Visuals::light()
        };
        v.window_fill = p.card;
        v.panel_fill = p.background;
        v.override_text_color = Some(p.text);
        v.widgets.inactive.rounding = 6.0.into();
        v.widgets.hovered.rounding = 6.0.into();
        v.widgets.active.rounding = 6.0.into();
        v.widgets.noninteractive.rounding = 6.0.into();
        v.widgets.inactive.bg_stroke = Stroke::new(1.0, p.card_border);
        v.widgets.hovered.bg_stroke = Stroke::new(1.0, p.accent);
        v.widgets.active.bg_stroke = Stroke::new(2.0, p.accent);
        ctx.set_visuals(v);
        let mut style = (*ctx.style()).clone();
        style.spacing.item_spacing = egui::vec2(10.0, 8.0);
        style.spacing.button_padding = egui::vec2(14.0, 9.0);
        ctx.set_style(style);
    }

    fn refresh_qr(&mut self, ctx: &egui::Context) {
        let Some(payload) = self.status.qr_uri.clone() else {
            self.qr_texture = None;
            self.qr_payload = None;
            return;
        };
        if self.qr_payload.as_deref() == Some(payload.as_str()) {
            return;
        }
        if let Some(image) = qr_to_image(&payload, 8) {
            self.qr_texture =
                Some(ctx.load_texture("pairing_qr", image, egui::TextureOptions::NEAREST));
            self.qr_payload = Some(payload);
        }
    }

    fn refresh(&mut self) {
        self.daemon.send(DaemonCommand::Refresh);
        self.monitors = host::display::list_displays().unwrap_or_default();
    }

    fn pairing(&mut self, ui: &mut egui::Ui, p: &UiPalette) {
        let l = self.language;
        egui::Frame::none()
            .fill(p.card)
            .stroke(Stroke::new(1.0, p.card_border))
            .rounding(12.0)
            .inner_margin(egui::Margin::same(22.0))
            .show(ui, |ui| {
                ui.set_width(ui.available_width());
                ui.label(
                    RichText::new(l.tr("pair"))
                        .size(21.0)
                        .strong()
                        .color(p.text),
                );
                ui.label(
                    RichText::new(l.tr("pair_help"))
                        .size(14.0)
                        .color(p.subtle_text),
                );
                ui.add_space(12.0);
                if ui.available_width() >= 540.0 {
                    ui.columns(2, |cols| {
                        self.pairing_info(&mut cols[0], p);
                        self.pairing_qr(&mut cols[1], p, 174.0);
                    });
                } else {
                    self.pairing_info(ui, p);
                    ui.add_space(14.0);
                    self.pairing_qr(ui, p, 150.0);
                }
            });
    }

    fn pairing_info(&mut self, ui: &mut egui::Ui, p: &UiPalette) {
        let l = self.language;
        ui.label(RichText::new(l.tr("pin")).size(13.0).color(p.subtle_text));
        ui.label(
            RichText::new(self.status.pin.as_deref().unwrap_or("— — — — — —"))
                .size(34.0)
                .strong()
                .color(p.text),
        );
        ui.add_space(12.0);
        ui.label(
            RichText::new(l.tr("fingerprint"))
                .size(13.0)
                .color(p.subtle_text),
        );
        let fingerprint = self
            .status
            .qr_uri
            .as_deref()
            .and_then(|uri| uri.split("fingerprint=").nth(1))
            .and_then(|v| v.split('&').next())
            .unwrap_or("—");
        let short = fingerprint.get(..16).unwrap_or(fingerprint);
        let grouped = short
            .as_bytes()
            .chunks(4)
            .map(|c| std::str::from_utf8(c).unwrap_or(""))
            .collect::<Vec<_>>()
            .join(":");
        ui.label(
            RichText::new(grouped)
                .monospace()
                .size(17.0)
                .strong()
                .color(p.text),
        );
        ui.label(
            RichText::new(l.tr("fingerprint_help"))
                .size(13.0)
                .color(p.subtle_text),
        );
        if fingerprint != "—" {
            ui.horizontal_wrapped(|ui| {
                if ui.button(l.tr("copy_full")).clicked() {
                    ui.ctx().copy_text(fingerprint.to_string());
                }
                if ui
                    .button(if self.show_full_fingerprint {
                        l.tr("hide_full")
                    } else {
                        l.tr("show_full")
                    })
                    .clicked()
                {
                    self.show_full_fingerprint = !self.show_full_fingerprint;
                }
            });
            if self.show_full_fingerprint {
                ui.add(
                    egui::Label::new(RichText::new(fingerprint).monospace().size(12.0)).wrap(true),
                );
            }
        }
    }

    fn pairing_qr(&mut self, ui: &mut egui::Ui, p: &UiPalette, side: f32) {
        let l = self.language;
        ui.vertical_centered(|ui| {
            egui::Frame::none()
                .fill(Color32::WHITE)
                .rounding(8.0)
                .inner_margin(egui::Margin::same(10.0))
                .show(ui, |ui| {
                    if let Some(texture) = &self.qr_texture {
                        ui.image((texture.id(), Vec2::splat(side)));
                    } else {
                        ui.allocate_ui(Vec2::splat(side), |ui| {
                            ui.centered_and_justified(|ui| {
                                ui.label(
                                    RichText::new(l.tr("waiting_qr")).color(Color32::DARK_GRAY),
                                );
                            });
                        });
                    }
                });
            if ui
                .add_enabled(
                    self.qr_texture.is_some(),
                    egui::Button::new(l.tr("enlarge")),
                )
                .clicked()
            {
                self.show_qr = true;
            }
        });
        let _ = p;
    }

    fn host_status(&mut self, ui: &mut egui::Ui, p: &UiPalette) {
        let l = self.language;
        ui.label(RichText::new(l.tr("status")).size(20.0).strong());
        ui.add_space(4.0);
        let state = if !self.status.connected {
            l.tr("connecting")
        } else {
            match self.status.state {
                UiState::Idle => l.tr("idle"),
                UiState::Waiting => l.tr("waiting"),
                UiState::Connected => l.tr("connected"),
                UiState::Streaming => l.tr("streaming"),
            }
        };
        ui.horizontal(|ui| {
            let dot = if self.status.connected {
                p.accent
            } else {
                p.warning
            };
            let (rect, _) = ui.allocate_exact_size(Vec2::splat(9.0), egui::Sense::hover());
            ui.painter().circle_filled(rect.center(), 4.5, dot);
            ui.label(RichText::new(state).strong().size(15.0));
        });
        ui.label(
            RichText::new(format!(
                "{}: {}",
                l.tr("daemon"),
                if self.status.connected {
                    l.tr("online")
                } else {
                    l.tr("offline")
                }
            ))
            .color(p.subtle_text),
        );
        ui.add_space(8.0);
        ui.horizontal_wrapped(|ui| {
            let can_start = self.status.connected && self.status.state == UiState::Connected;
            let start = egui::Button::new(RichText::new(l.tr("start")).color(Color32::WHITE))
                .fill(Color32::from_rgb(112, 39, 200))
                .min_size(egui::vec2(120.0, 40.0));
            if ui.add_enabled(can_start, start).clicked() {
                self.daemon.send(DaemonCommand::StartStream);
            }
            if ui
                .add_enabled(
                    self.status.state == UiState::Streaming,
                    egui::Button::new(l.tr("stop")).min_size(egui::vec2(110.0, 40.0)),
                )
                .clicked()
            {
                self.daemon.send(DaemonCommand::StopStream);
            }
            if ui
                .add(egui::Button::new(l.tr("refresh")).min_size(egui::vec2(90.0, 40.0)))
                .clicked()
            {
                self.refresh();
            }
        });
        if !can_pair_start(self.status.state) {
            ui.label(
                RichText::new(l.tr("stream_help"))
                    .size(13.0)
                    .color(p.subtle_text),
            );
        }
        ui.label(
            RichText::new(l.tr("controls_help"))
                .size(13.0)
                .color(p.subtle_text),
        );
    }

    fn header_controls(&mut self, ui: &mut egui::Ui) {
        let l = self.language;
        if ui.button(l.tr("logs")).clicked() {
            self.show_logs = true;
        }
        ui.checkbox(&mut self.dark_mode, l.tr("theme_dark"));
        let language_menu = egui::ComboBox::from_id_source("language")
            .selected_text(self.language.name())
            .width(140.0)
            .show_ui(ui, |ui| {
                for choice in [Language::En, Language::PtBr, Language::Th] {
                    if ui
                        .selectable_value(&mut self.language, choice, choice.name())
                        .changed()
                    {
                        if let Err(err) = choice.save() {
                            self.last_warning = Some(format!("{}: {err}", l.tr("language")));
                        }
                    }
                }
            });
        if language_menu.inner.is_some() {
            let (up, down, home, end, enter) = ui.input(|i| {
                (
                    i.key_pressed(egui::Key::ArrowUp),
                    i.key_pressed(egui::Key::ArrowDown),
                    i.key_pressed(egui::Key::Home),
                    i.key_pressed(egui::Key::End),
                    i.key_pressed(egui::Key::Enter),
                )
            });
            let options = [Language::En, Language::PtBr, Language::Th];
            let index = options
                .iter()
                .position(|choice| *choice == self.language)
                .unwrap_or(0);
            let next = if home {
                Some(0)
            } else if end {
                Some(2)
            } else if up {
                Some(index.saturating_sub(1))
            } else if down {
                Some((index + 1).min(2))
            } else {
                None
            };
            if let Some(next) = next {
                self.language = options[next];
                if let Err(err) = self.language.save() {
                    self.last_warning = Some(format!("{}: {err}", l.tr("language")));
                }
            }
            if enter {
                ui.memory_mut(|memory| memory.close_popup());
            }
        }
        ui.label(l.tr("language"));
    }

    fn monitor_list(&mut self, ui: &mut egui::Ui, p: &UiPalette) {
        let l = self.language;
        ui.label(RichText::new(l.tr("monitors")).size(20.0).strong());
        ui.add_space(5.0);
        if self.monitors.is_empty() {
            ui.label(RichText::new(l.tr("no_monitors")).color(p.subtle_text));
        }
        for monitor in &self.monitors {
            ui.horizontal_wrapped(|ui| {
                ui.label(RichText::new(&monitor.name).strong());
                if monitor.primary {
                    ui.label(RichText::new(l.tr("primary")).size(12.0).color(p.accent));
                }
                if let (Some(w), Some(h)) = (monitor.width, monitor.height) {
                    ui.label(RichText::new(format!("{w} × {h}")).color(p.subtle_text));
                }
            });
        }
        for stream in &self.streams {
            ui.horizontal_wrapped(|ui| {
                let label = format!(
                    "{} {} · {}",
                    l.tr("stream"),
                    stream.id,
                    if stream.running {
                        l.tr("active")
                    } else {
                        l.tr("inactive")
                    }
                );
                ui.label(RichText::new(label).size(13.0));
                if stream.running && stream.width > 0 && stream.height > 0 {
                    ui.label(
                        RichText::new(format!(
                            "{} × {} · {} fps",
                            stream.width, stream.height, stream.fps
                        ))
                        .size(12.0)
                        .color(p.subtle_text),
                    );
                }
                let connected = self.status.connected
                    && matches!(self.status.state, UiState::Connected | UiState::Streaming);
                let action = if stream.running {
                    l.tr("stop_short")
                } else {
                    l.tr("start_short")
                };
                if ui
                    .add_enabled(connected, egui::Button::new(action))
                    .clicked()
                {
                    self.daemon.send(if stream.running {
                        DaemonCommand::StopMonitor(stream.id)
                    } else {
                        DaemonCommand::StartMonitor(stream.id)
                    });
                    self.last_stream_poll = Instant::now() - Duration::from_secs(5);
                }
            });
        }
    }
}

fn can_pair_start(state: UiState) -> bool {
    matches!(state, UiState::Connected | UiState::Streaming)
}

impl eframe::App for HostUiApp {
    fn update(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        if !self.shutdown_initiated {
            match self.shutdown_rx.try_recv() {
                Ok(()) => {
                    self.shutdown_initiated = true;
                    self.daemon.send(DaemonCommand::Shutdown);
                    ctx.send_viewport_cmd(egui::ViewportCommand::Close);
                }
                Err(TryRecvError::Disconnected) => self.shutdown_initiated = true,
                Err(TryRecvError::Empty) => {}
            }
        }
        while let Some(event) = self.daemon.try_recv() {
            match event {
                DaemonEvent::Status(status) => {
                    self.status = status;
                    if self.status.connected {
                        self.last_error = None;
                    }
                    self.last_warning = None;
                }
                DaemonEvent::Error(err) => {
                    let (source, level, message) = classify_log_entry(&err, "ERROR");
                    self.push_log(source, level, message);
                    if level == "ERROR" {
                        self.last_error = Some(err);
                    }
                }
                DaemonEvent::Warning(warning) => {
                    let (source, level, message) = classify_log_entry(&warning, "WARN");
                    self.push_log(source, level, message);
                    if level == "WARN" {
                        self.last_warning = Some(warning);
                    }
                }
            }
        }
        self.refresh_qr(ctx);
        if let Some(rx) = &self.streams_rx {
            match rx.try_recv() {
                Ok(streams) => {
                    self.streams = streams;
                    self.streams_rx = None;
                }
                Err(TryRecvError::Disconnected) => {
                    self.streams_rx = None;
                }
                Err(TryRecvError::Empty) => {}
            }
        }
        if self.status.connected
            && self.streams_rx.is_none()
            && self.last_stream_poll.elapsed() >= Duration::from_secs(3)
        {
            self.last_stream_poll = Instant::now();
            let socket_path = self.socket_path.clone();
            let (tx, rx) = std::sync::mpsc::channel();
            self.streams_rx = Some(rx);
            std::thread::spawn(move || {
                let _ = tx.send(read_monitor_streams(socket_path));
            });
        }
        let p = if self.dark_mode {
            UiPalette::dark()
        } else {
            UiPalette::light()
        };
        self.apply_visuals(ctx, &p);
        let l = self.language;
        egui::TopBottomPanel::top("header")
            .frame(
                egui::Frame::none()
                    .fill(p.header)
                    .inner_margin(egui::Margin::symmetric(24.0, 14.0)),
            )
            .show(ctx, |ui| {
                let wide_header = ui.available_width() >= 720.0;
                ui.horizontal(|ui| {
                    if let Some(logo) = &self.logo {
                        ui.image((logo.id(), Vec2::splat(38.0)));
                    }
                    ui.vertical(|ui| {
                        ui.label(RichText::new(l.tr("title")).size(19.0).strong());
                        ui.label(
                            RichText::new(host::version::label())
                                .size(11.0)
                                .color(p.subtle_text),
                        );
                    });
                    if wide_header {
                        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                            self.header_controls(ui)
                        });
                    }
                });
                if !wide_header {
                    ui.add_space(8.0);
                    ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                        self.header_controls(ui)
                    });
                }
            });
        egui::CentralPanel::default()
            .frame(egui::Frame::none().fill(p.background))
            .show(ctx, |ui| {
                egui::ScrollArea::vertical()
                    .auto_shrink([false; 2])
                    .show(ui, |ui| {
                        ui.add_space(18.0);
                        ui.horizontal(|ui| {
                            ui.add_space(24.0);
                            ui.vertical(|ui| {
                                ui.set_max_width((ui.available_width() - 24.0).max(200.0));
                                ui.label(RichText::new(l.tr("subtitle")).size(28.0).strong());
                                ui.add_space(10.0);
                                self.pairing(ui, &p);
                                ui.add_space(20.0);
                                if ui.available_width() >= 620.0 {
                                    ui.columns(2, |cols| {
                                        self.host_status(&mut cols[0], &p);
                                        self.monitor_list(&mut cols[1], &p);
                                    });
                                } else {
                                    self.host_status(ui, &p);
                                    ui.add_space(20.0);
                                    self.monitor_list(ui, &p);
                                }
                                ui.add_space(18.0);
                                ui.separator();
                                if let Some(error) = &self.last_error {
                                    ui.colored_label(
                                        p.error,
                                        format!("{}: {error}", l.tr("error")),
                                    );
                                }
                                if let Some(warning) = &self.last_warning {
                                    ui.colored_label(
                                        p.warning,
                                        format!("{}: {warning}", l.tr("warning")),
                                    );
                                }
                                if ui.button(l.tr("details")).clicked() {
                                    self.show_details = !self.show_details;
                                }
                                if self.show_details {
                                    ui.label(format!(
                                        "{}: {}",
                                        l.tr("version"),
                                        host::version::label()
                                    ));
                                    ui.label("Local IPC · Unix socket");
                                }
                                ui.add_space(24.0);
                            });
                        });
                    });
            });
        if self.show_logs {
            egui::Window::new(l.tr("logs"))
                .open(&mut self.show_logs)
                .default_size([700.0, 400.0])
                .vscroll(true)
                .show(ctx, |ui| {
                    ui.horizontal_wrapped(|ui| {
                        if ui.button(l.tr("copy_logs")).clicked() {
                            ui.ctx().copy_text(
                                self.logs.iter().cloned().collect::<Vec<_>>().join("\n"),
                            );
                        }
                        if ui.button(l.tr("clear")).clicked() {
                            self.logs.clear();
                        }
                        ui.checkbox(&mut self.show_debug_logs, "DEBUG");
                        ui.checkbox(&mut self.show_info_logs, "INFO");
                        ui.checkbox(&mut self.show_warn_logs, "WARN");
                        ui.checkbox(&mut self.show_error_logs, "ERROR");
                    });
                    ui.separator();
                    for line in &self.logs {
                        let visible = if line.contains("][DEBUG]") {
                            self.show_debug_logs
                        } else if line.contains("][INFO]") {
                            self.show_info_logs
                        } else if line.contains("][WARN]") {
                            self.show_warn_logs
                        } else {
                            self.show_error_logs
                        };
                        if visible {
                            ui.label(RichText::new(line).monospace().size(12.0));
                        }
                    }
                });
        }
        if self.show_qr {
            egui::Window::new(l.tr("pair"))
                .open(&mut self.show_qr)
                .collapsible(false)
                .resizable(false)
                .show(ctx, |ui| {
                    if let Some(texture) = &self.qr_texture {
                        let side = ctx
                            .screen_rect()
                            .width()
                            .min(ctx.screen_rect().height())
                            .min(520.0)
                            * 0.7;
                        ui.image((texture.id(), Vec2::splat(side)));
                    }
                });
        }
        ctx.request_repaint_after(Duration::from_millis(200));
    }
}

fn install_fonts(ctx: &egui::Context) {
    let mut fonts = FontDefinitions::default();
    fonts.font_data.insert(
        "ubuntu-sans".into(),
        FontData::from_static(include_bytes!(
            "../../presentation/assets/UbuntuSans-Regular.ttf"
        )),
    );
    fonts.font_data.insert(
        "noto-thai".into(),
        FontData::from_static(include_bytes!(
            "../../presentation/assets/NotoSansThai-Regular.ttf"
        )),
    );
    let proportional = fonts.families.entry(FontFamily::Proportional).or_default();
    proportional.insert(0, "noto-thai".into());
    proportional.insert(0, "ubuntu-sans".into());
    fonts
        .families
        .entry(FontFamily::Monospace)
        .or_default()
        .push("noto-thai".into());
    ctx.set_fonts(fonts);
}

impl Drop for HostUiApp {
    fn drop(&mut self) {
        logging::info("ui", "Host UI closed");
        self.daemon.send(DaemonCommand::Shutdown);
    }
}

fn classify_log_entry(
    raw: &str,
    default_level: &'static str,
) -> (&'static str, &'static str, String) {
    if let Some(rest) = raw.strip_prefix("[HOSTD][") {
        if let Some((level, message)) = rest.split_once("] ") {
            let level = match level {
                "DEBUG" => "DEBUG",
                "INFO" => "INFO",
                "WARN" => "WARN",
                "ERROR" => "ERROR",
                _ => "INFO",
            };
            return ("HOSTD", level, message.to_string());
        }
    }
    ("UI", default_level, raw.to_string())
}

#[derive(Debug)]
struct MonitorStream {
    id: u32,
    running: bool,
    width: u32,
    height: u32,
    fps: String,
}

fn read_monitor_streams(path: PathBuf) -> Vec<MonitorStream> {
    let Ok(mut socket) = UnixStream::connect(path) else {
        return Vec::new();
    };
    let _ = socket.set_read_timeout(Some(Duration::from_millis(400)));
    if socket.write_all(b"streams\n").is_err() {
        return Vec::new();
    }
    let mut reader = BufReader::new(socket);
    let mut line = String::new();
    if reader.read_line(&mut line).is_err() || !line.starts_with("protocol=") {
        return Vec::new();
    }
    line.clear();
    if reader.read_line(&mut line).is_err() || line.trim() != "streams:" {
        return Vec::new();
    }
    let mut result = Vec::new();
    for _ in 0..3 {
        line.clear();
        if !matches!(reader.read_line(&mut line), Ok(n) if n > 0) {
            break;
        }
        let fields: Vec<&str> = line.trim().split(',').collect();
        if fields.len() < 10 {
            continue;
        }
        if let Ok(id) = fields[0].parse() {
            result.push(MonitorStream {
                id,
                running: fields[5] == "true",
                width: fields[6].parse().unwrap_or(0),
                height: fields[7].parse().unwrap_or(0),
                fps: fields[8].to_string(),
            });
        }
    }
    result
}
