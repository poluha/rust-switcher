use std::{env, path::PathBuf, process::Command};

fn main() {
    println!("cargo:rerun-if-changed=native");
    if env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("macos") {
        return;
    }
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    let mut archive = Command::new("ar");
    archive.arg("crs").arg(out.join("libswitcher.a"));
    for file in ["App", "Field", "Pasteboard", "Terminal", "Warp", "Sheet"] {
        let obj = out.join(format!("{file}.o"));
        let status = Command::new("clang")
            .args([
                "-fobjc-arc",
                "-fmodules",
                "-Wall",
                "-Wextra",
                "-Werror",
                "-O2",
            ])
            .arg(format!(
                "-fmodules-cache-path={}",
                out.join("modules").display()
            ))
            .args([
                "-target",
                &env::var("TARGET").unwrap(),
                "-mmacosx-version-min=13.0",
            ])
            .arg("-c")
            .arg(format!("native/{file}.m"))
            .arg("-o")
            .arg(&obj)
            .status()
            .expect("Xcode Command Line Tools required");
        assert!(status.success(), "failed to compile {file}");
        archive.arg(obj);
    }
    assert!(archive.status().unwrap().success());
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=switcher");
    println!("cargo:rustc-link-lib=objc");
    for framework in [
        "AppKit",
        "Carbon",
        "ApplicationServices",
        "ServiceManagement",
    ] {
        println!("cargo:rustc-link-lib=framework={framework}");
    }
}
