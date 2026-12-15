fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("linux") {
        return;
    }
    println!("cargo:rustc-link-lib=X11");
    println!("cargo:rustc-link-lib=Xext");
}
