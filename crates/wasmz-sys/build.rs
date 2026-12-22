use std::env;
use std::path::{Path, PathBuf};
use std::process::Command;

fn main() {
    let wasi = cfg!(feature = "wasi");
    if cfg!(feature = "dynamic") {
        println!("cargo:rerun-if-env-changed=WASMZ_SDK");
        let sdk =
            PathBuf::from(env::var_os("WASMZ_SDK").expect("dynamic linking requires WASMZ_SDK"))
                .canonicalize()
                .expect("invalid WASMZ_SDK path");
        let lib = sdk.join("lib");
        assert!(lib.is_dir(), "missing SDK lib directory");
        println!("cargo:rustc-link-search=native={}", lib.display());
        if wasi {
            println!("cargo:rustc-link-lib=dylib=wasmz-wasi");
        }
        println!("cargo:rustc-link-lib=dylib=wasmz-engine");
        return;
    }
    let wasmz_root = locate_wasmz_root();
    rerun_if_changed(&wasmz_root);
    println!(
        "cargo:rerun-if-changed={}",
        wasmz_root.join("include").display()
    );

    if Command::new("zig").arg("version").output().is_err() {
        panic!(
            "zig is required to build wasmz-sys (Zig 0.17). \
             Install from https://ziglang.org/download/"
        );
    }

    let out_prefix = PathBuf::from(env::var("OUT_DIR").unwrap()).join("wasmz-zig-out");

    let zig_optimize =
        env::var("WASMZ_OPTIMIZE").unwrap_or_else(|_| match env::var("OPT_LEVEL").as_deref() {
            Ok("s") | Ok("z") => "small".to_string(),
            _ => "fast".to_string(),
        });

    let mut zig = Command::new("zig");
    zig.args([
        "build",
        if wasi { "static-lib" } else { "engine-static" },
        &format!("-Doptimize={zig_optimize}"),
        "--prefix",
    ])
    .arg(&out_prefix);
    if let Some(target) = zig_target() {
        zig.arg(format!("-Dtarget={target}"));
    }

    let status = zig
        .current_dir(&wasmz_root)
        .status()
        .expect("failed to spawn zig");

    if !status.success() {
        panic!("zig build static-lib failed with status: {status}");
    }

    let lib_dir = out_prefix.join("lib");
    println!("cargo:rustc-link-search=native={}", lib_dir.display());
    println!(
        "cargo:rustc-link-lib=static={}",
        if wasi { "wasmz" } else { "wasmz-engine" }
    );

    let target_os = env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    if target_os != "windows" {
        println!("cargo:rustc-link-lib=c");
    }
}

/// Map Cargo's target triple components to the corresponding Zig target so
/// cross-compilation (macOS arm64 -> x86_64, Linux musl, Windows MSVC, and
/// glibc 2.28 baseline builds) always produces a matching static library.
fn zig_target() -> Option<String> {
    let arch = env::var("CARGO_CFG_TARGET_ARCH").ok()?;
    let os = env::var("CARGO_CFG_TARGET_OS").ok()?;
    let abi = env::var("CARGO_CFG_TARGET_ENV").unwrap_or_default();
    match (os.as_str(), abi.as_str()) {
        ("windows", "gnu") => Some(format!("{arch}-windows-gnu")),
        ("windows", _) => Some(format!("{arch}-windows-msvc")),
        ("macos", _) => Some(format!("{arch}-macos")),
        ("linux", "musl") => Some(format!("{arch}-linux-musl")),
        ("linux", "gnu") => Some(format!("{arch}-linux-gnu.2.28")),
        _ => None,
    }
}

fn locate_wasmz_root() -> PathBuf {
    if let Ok(root) = env::var("WASMZ_ROOT") {
        let root = PathBuf::from(root);
        assert_wasmz_root(&root);
        return root;
    }

    let manifest_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    let root = manifest_dir.join("../..");
    assert_wasmz_root(&root);
    root.canonicalize().unwrap_or(root)
}

fn assert_wasmz_root(root: &Path) {
    if !root.join("build.zig").is_file() {
        panic!(
            "invalid wasmz root at {}: build.zig not found",
            root.display()
        );
    }
}

fn rerun_if_changed(wasmz_root: &Path) {
    println!(
        "cargo:rerun-if-changed={}",
        wasmz_root.join("build.zig").display()
    );
    println!(
        "cargo:rerun-if-changed={}",
        wasmz_root.join("include/wasmz.h").display()
    );
    println!("cargo:rerun-if-env-changed=ZIG");
    println!("cargo:rerun-if-env-changed=PATH");
    println!("cargo:rerun-if-env-changed=WASMZ_ROOT");
    println!("cargo:rerun-if-env-changed=WASMZ_OPTIMIZE");

    for path in walk_dir(wasmz_root.join("src")) {
        if path.extension().is_some_and(|ext| ext == "zig") {
            println!("cargo:rerun-if-changed={}", path.display());
        }
    }
}

fn walk_dir(dir: PathBuf) -> Vec<PathBuf> {
    let mut out = Vec::new();
    if let Ok(entries) = std::fs::read_dir(dir) {
        for entry in entries.flatten() {
            let path = entry.path();
            if path.is_dir() {
                out.extend(walk_dir(path));
            } else {
                out.push(path);
            }
        }
    }
    out
}
