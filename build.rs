use std::{env, path::PathBuf, process::Command};

fn main() {
    if env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        windows_icon();
        return;
    }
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

fn windows_icon() {
    println!("cargo:rerun-if-changed=platforms/windows/wooc.rc");
    println!("cargo:rerun-if-changed=platforms/windows/wooc.ico");
    println!("cargo:rerun-if-changed=platforms/windows/wooc.manifest");
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    let target = env::var("TARGET").unwrap();
    let resource = if target.ends_with("msvc") {
        let file = out.join("wooc.res");
        let rc = find_rc(&target);
        assert!(Command::new(rc)
            .current_dir("platforms/windows")
            .arg("/fo")
            .arg(&file)
            .arg("wooc.rc")
            .status()
            .unwrap()
            .success());
        file
    } else {
        println!("cargo:rerun-if-env-changed=WINDRES");
        let file = out.join("wooc.o");
        let arch = target.split('-').next().unwrap();
        let windres = env::var("WINDRES").unwrap_or_else(|_| format!("{arch}-w64-mingw32-windres"));
        assert!(Command::new(windres)
            .current_dir("platforms/windows")
            .args(["wooc.rc", "-O", "coff", "-o"])
            .arg(&file)
            .status()
            .unwrap()
            .success());
        file
    };
    println!("cargo:rustc-link-arg-bin=wooc={}", resource.display());
}

#[cfg(windows)]
fn find_rc(target: &str) -> PathBuf {
    find_msvc_tools::find_windows_sdk(target)
        .and_then(|sdk| sdk.path().map(|p| p.join("rc.exe")).find(|p| p.is_file()))
        .unwrap_or_else(|| "rc.exe".into())
}

#[cfg(not(windows))]
fn find_rc(_: &str) -> PathBuf {
    "llvm-rc".into()
}
