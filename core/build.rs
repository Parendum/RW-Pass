fn main() {
    let directory = "vendor/zxcvbn";
    for name in ["zxcvbn.c", "zxcvbn.h", "dict-src.h"] {
        println!("cargo:rerun-if-changed={directory}/{name}");
    }
    let mut build = cc::Build::new();
    build
        .file(format!("{directory}/zxcvbn.c"))
        .include(directory)
        .std("c11")
        // Namespace the two public C symbols to avoid collisions in native clients.
        .define("ZxcvbnMatch", "rw_pass_zxcvbn_match")
        .define("ZxcvbnFreeInfo", "rw_pass_zxcvbn_free_info");
    if std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc") {
        build.flag("/utf-8");
    }
    build.compile("rw_pass_zxcvbn");
    if std::env::var("CARGO_CFG_TARGET_FAMILY")
        .unwrap_or_default()
        .split(',')
        .any(|family| family == "unix")
    {
        println!("cargo:rustc-link-lib=m");
    }
}
