use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone, Copy)]
pub enum LogLevel {
    Debug,
    Info,
    Warn,
    Error,
}

pub fn debug(tag: &str, message: impl AsRef<str>) {
    log(LogLevel::Debug, tag, message.as_ref());
}
pub fn info(tag: &str, message: impl AsRef<str>) {
    log(LogLevel::Info, tag, message.as_ref());
}
pub fn warn(tag: &str, message: impl AsRef<str>) {
    log(LogLevel::Warn, tag, message.as_ref());
}
pub fn error(tag: &str, message: impl AsRef<str>) {
    log(LogLevel::Error, tag, message.as_ref());
}

fn timestamp() -> String {
    let duration = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    let seconds = duration.as_secs() as libc::time_t;
    let mut utc = std::mem::MaybeUninit::<libc::tm>::uninit();
    // gmtime_r writes to our own storage and is safe to call concurrently.
    let valid = unsafe { !libc::gmtime_r(&seconds, utc.as_mut_ptr()).is_null() };
    if !valid {
        return "1970-01-01T00:00:00.000Z".into();
    }
    let utc = unsafe { utc.assume_init() };
    format!(
        "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}.{:03}Z",
        utc.tm_year + 1900,
        utc.tm_mon + 1,
        utc.tm_mday,
        utc.tm_hour,
        utc.tm_min,
        utc.tm_sec,
        duration.subsec_millis()
    )
}

fn log(level: LogLevel, tag: &str, message: &str) {
    let level_label = match level {
        LogLevel::Debug => "DEBUG",
        LogLevel::Info => "INFO",
        LogLevel::Warn => "WARN",
        LogLevel::Error => "ERROR",
    };
    let tag = tag.replace(['\n', '\r'], " ");
    let message = message.replace(['\n', '\r'], " ");
    let line = format!(
        "{} level={} app=parallax-host module={} message={}",
        timestamp(),
        level_label,
        tag,
        message
    );
    match level {
        LogLevel::Warn | LogLevel::Error => eprintln!("{line}"),
        LogLevel::Debug | LogLevel::Info => println!("{line}"),
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn timestamp_is_rfc3339_utc() {
        let value = super::timestamp();
        assert_eq!(value.len(), 24);
        assert_eq!(&value[10..11], "T");
        assert!(value.ends_with('Z'));
    }
}
