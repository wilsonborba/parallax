/// Version metadata is embedded in each native binary at build time.
pub const VERSION: &str = env!("CARGO_PKG_VERSION");
pub const DEPLOYED_AT: &str = env!("PARALLAX_DEPLOYED_AT");

pub fn label() -> String {
    if DEPLOYED_AT.is_empty() {
        format!("v{VERSION} · development")
    } else {
        format!(
            "v{VERSION} · {} {} ICT",
            &DEPLOYED_AT[..10],
            &DEPLOYED_AT[11..19]
        )
    }
}

pub fn json() -> String {
    let deployed = if DEPLOYED_AT.is_empty() {
        "null".to_string()
    } else {
        format!("\"{DEPLOYED_AT}\"")
    };
    format!("{{\"version\":\"{VERSION}\",\"deployed_at\":{deployed}}}")
}

/// Response envelope used by the loopback version discovery endpoint.
pub fn discovery_json() -> String {
    format!(
        "{{\"message\":{{\"code\":\"version_retrieved\",\"text\":\"Parallax backend version retrieved.\"}},\"data\":{{\"app_id\":\"parallax\",\"version\":\"{VERSION}\",\"deployed_at\":{}}}}}",
        if DEPLOYED_AT.is_empty() {
            "null".to_string()
        } else {
            format!("\"{DEPLOYED_AT}\"")
        }
    )
}
