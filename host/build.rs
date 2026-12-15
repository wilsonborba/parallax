fn main() {
    println!("cargo:rerun-if-env-changed=PARALLAX_DEPLOYED_AT");
    let deployed = std::env::var("PARALLAX_DEPLOYED_AT").unwrap_or_default();
    if !deployed.is_empty() {
        let b = deployed.as_bytes();
        let valid = b.len() == 25
            && b[4] == b'-'
            && b[7] == b'-'
            && b[10] == b'T'
            && b[13] == b':'
            && b[16] == b':'
            && &b[19..] == b"+07:00"
            && [0, 1, 2, 3, 5, 6, 8, 9, 11, 12, 14, 15, 17, 18]
                .iter()
                .all(|i| b[*i].is_ascii_digit());
        assert!(
            valid,
            "PARALLAX_DEPLOYED_AT must be RFC3339 YYYY-MM-DDTHH:mm:ss+07:00"
        );
        let number = |a, z| deployed[a..z].parse::<u32>().unwrap();
        let (year, month, day) = (number(0, 4), number(5, 7), number(8, 10));
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
        let days = match month {
            1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
            4 | 6 | 9 | 11 => 30,
            2 if leap => 29,
            2 => 28,
            _ => 0,
        };
        assert!(
            year > 0
                && day > 0
                && day <= days
                && number(11, 13) < 24
                && number(14, 16) < 60
                && number(17, 19) < 60,
            "PARALLAX_DEPLOYED_AT must be a valid date and time"
        );
    }
    println!("cargo:rustc-env=PARALLAX_DEPLOYED_AT={deployed}");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("linux") {
        println!("cargo:rustc-link-lib=X11");
        println!("cargo:rustc-link-lib=Xext");
    }
}
