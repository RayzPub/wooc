use std::{env, path::PathBuf, process::Command};

fn main() {
    println!("cargo:rerun-if-changed=platforms/macos/src");
    if env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("macos") {
        return;
    }
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    let obj = out.join("host.o");
    let arch = match env::var("CARGO_CFG_TARGET_ARCH").unwrap().as_str() {
        "aarch64" => "arm64",
        "x86_64" => "x86_64",
        _ => panic!("unsupported Mac architecture"),
    };
    let mut cc = Command::new(env::var_os("CC").unwrap_or_else(|| "clang".into()));
    cc.args([
        "-target",
        &format!("{arch}-apple-macos12.0"),
        "-fobjc-arc",
        "-fblocks",
        "-Wall",
        "-O2",
    ]);
    if let Some(root) = env::var_os("SDKROOT") {
        cc.arg("-isysroot").arg(root);
    }
    assert!(cc
        .args(["-c", "platforms/macos/src/host.m", "-o"])
        .arg(&obj)
        .status()
        .unwrap()
        .success());
    assert!(
        Command::new(env::var_os("AR").unwrap_or_else(|| "ar".into()))
            .arg("rcs")
            .arg(out.join("libdvhost.a"))
            .arg(obj)
            .status()
            .unwrap()
            .success()
    );
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=dvhost");
    for framework in [
        "AppKit",
        "ApplicationServices",
        "CoreGraphics",
        "AVFoundation",
        "AudioToolbox",
        "Security",
        "Foundation",
    ] {
        println!("cargo:rustc-link-lib=framework={framework}");
    }
    println!("cargo:rustc-link-lib=objc");
}
