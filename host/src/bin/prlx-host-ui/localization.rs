use std::path::PathBuf;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Language {
    En,
    PtBr,
    Th,
}

impl Language {
    pub fn code(self) -> &'static str {
        match self {
            Self::En => "en",
            Self::PtBr => "pt-BR",
            Self::Th => "th",
        }
    }
    pub fn name(self) -> &'static str {
        match self {
            Self::En => "English",
            Self::PtBr => "Português (Brasil)",
            Self::Th => "ไทย",
        }
    }
    fn from_code(code: &str) -> Self {
        let code = code.to_ascii_lowercase();
        if code.starts_with("pt") {
            Self::PtBr
        } else if code.starts_with("th") {
            Self::Th
        } else {
            Self::En
        }
    }
    pub fn load() -> Self {
        if let Ok(saved) = std::fs::read_to_string(config_path()) {
            return Self::from_code(saved.trim());
        }
        let locale = ["LC_ALL", "LC_MESSAGES", "LANG"]
            .into_iter()
            .filter_map(|key| std::env::var(key).ok())
            .find(|v| !v.is_empty())
            .unwrap_or_default();
        Self::from_code(&locale)
    }
    pub fn save(self) -> std::io::Result<()> {
        let path = config_path();
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        std::fs::write(path, self.code())
    }
    pub fn tr(self, key: &str) -> &'static str {
        let (en, pt, th) = match key {
            "title" => ("Parallax Host", "Parallax Host", "Parallax Host"),
            "subtitle" => ("Connect your headset", "Conecte seu headset", "เชื่อมต่อชุดหูฟัง"),
            "pair" => ("Connect securely", "Conexão segura", "เชื่อมต่ออย่างปลอดภัย"),
            "pair_help" => (
                "Open Parallax on your headset and scan this code.",
                "Abra o Parallax no headset e escaneie este código.",
                "เปิด Parallax บนชุดหูฟังแล้วสแกนรหัสนี้",
            ),
            "pin" => ("Pairing PIN", "PIN de pareamento", "PIN สำหรับจับคู่"),
            "fingerprint" => (
                "Host fingerprint",
                "Identificação do host",
                "ลายนิ้วมือของโฮสต์",
            ),
            "copy_full" => (
                "Copy full fingerprint",
                "Copiar identificação completa",
                "คัดลอกลายนิ้วมือทั้งหมด",
            ),
            "show_full" => (
                "Show full fingerprint",
                "Mostrar identificação completa",
                "แสดงลายนิ้วมือทั้งหมด",
            ),
            "hide_full" => (
                "Hide full fingerprint",
                "Ocultar identificação completa",
                "ซ่อนลายนิ้วมือทั้งหมด",
            ),
            "fingerprint_help" => (
                "For manual or USB pairing, enter PIN/fingerprint.",
                "Manual ou USB: informe PIN/identificação.",
                "สำหรับการเชื่อมต่อด้วยตนเองหรือ USB ให้ป้อน PIN/ลายนิ้วมือ",
            ),
            "waiting_qr" => (
                "Waiting for pairing code…",
                "Aguardando código de pareamento…",
                "กำลังรอรหัสจับคู่…",
            ),
            "enlarge" => ("Enlarge QR", "Ampliar QR", "ขยาย QR"),
            "close" => ("Close", "Fechar", "ปิด"),
            "status" => ("Host status", "Status do host", "สถานะโฮสต์"),
            "connecting" => ("Connecting", "Conectando", "กำลังเชื่อมต่อ"),
            "waiting" => ("Ready to pair", "Pronto para parear", "พร้อมจับคู่"),
            "connected" => ("Headset connected", "Headset conectado", "เชื่อมต่อชุดหูฟังแล้ว"),
            "streaming" => ("Streaming", "Transmitindo", "กำลังสตรีม"),
            "idle" => ("Idle", "Ocioso", "ว่าง"),
            "daemon" => ("Host service", "Serviço do host", "บริการโฮสต์"),
            "online" => ("Running", "Em execução", "กำลังทำงาน"),
            "offline" => ("Connecting…", "Conectando…", "กำลังเชื่อมต่อ…"),
            "stream" => ("Stream", "Transmissão", "สตรีม"),
            "active" => ("Active", "Ativa", "กำลังทำงาน"),
            "inactive" => ("Inactive", "Inativa", "ไม่ได้ใช้งาน"),
            "start_short" => ("Start", "Iniciar", "เริ่ม"),
            "stop_short" => ("Stop", "Parar", "หยุด"),
            "monitors" => ("Monitors", "Monitores", "จอภาพ"),
            "no_monitors" => (
                "No monitor information available",
                "Informações de monitor indisponíveis",
                "ไม่มีข้อมูลจอภาพ",
            ),
            "primary" => ("Primary", "Principal", "จอหลัก"),
            "start" => ("Start stream", "Iniciar transmissão", "เริ่มสตรีม"),
            "stop" => ("Stop stream", "Parar transmissão", "หยุดสตรีม"),
            "refresh" => ("Refresh", "Atualizar", "รีเฟรช"),
            "controls_help" => (
                "Keep this host running while you use Parallax.",
                "Mantenha o host em execução enquanto usa o Parallax.",
                "เปิดโฮสต์นี้ไว้ขณะใช้งาน Parallax",
            ),
            "details" => ("Details", "Detalhes", "รายละเอียด"),
            "logs" => ("Logs", "Registros", "บันทึก"),
            "copy_logs" => ("Copy logs", "Copiar registros", "คัดลอกบันทึก"),
            "clear" => ("Clear", "Limpar", "ล้าง"),
            "theme_dark" => ("Dark", "Escuro", "มืด"),
            "language" => ("Language", "Idioma", "ภาษา"),
            "version" => ("Version", "Versão", "เวอร์ชัน"),
            "error" => ("Host error", "Erro do host", "ข้อผิดพลาดของโฮสต์"),
            "warning" => ("Notice", "Aviso", "ประกาศ"),
            "stream_help" => (
                "Connect a headset before starting a stream.",
                "Conecte um headset antes de iniciar a transmissão.",
                "เชื่อมต่อชุดหูฟังก่อนเริ่มสตรีม",
            ),
            _ => ("", "", ""),
        };
        match self {
            Self::En => en,
            Self::PtBr => pt,
            Self::Th => th,
        }
    }
}
fn config_path() -> PathBuf {
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".config")))
        .unwrap_or_else(|| PathBuf::from("."));
    base.join("parallax").join("host-ui-language")
}

#[cfg(test)]
mod tests {
    use super::Language;
    #[test]
    fn locale_codes_choose_supported_language() {
        assert_eq!(Language::from_code("pt_BR.UTF-8"), Language::PtBr);
        assert_eq!(Language::from_code("th_TH.UTF-8"), Language::Th);
        assert_eq!(Language::from_code("en_US.UTF-8"), Language::En);
    }
}
