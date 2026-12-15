//! Regenerates UniFFI Swift bindings and C headers whenever the Rust backend
//! changes. Uses `uniffi_bindgen` in source mode (`src:<crate>`) so it can run
//! before `mink-backend` itself is compiled.
//!
//! Convention: every domain lives at `src/backend/<domain>/` as a Cargo package
//! named `mink-<domain>` that depends on `uniffi` and calls
//! `uniffi::setup_scaffolding!()` in its entry file. Domains discovered this way
//! are generated automatically.

use std::fs;
use std::path::{Path, PathBuf};

use uniffi::{GenerateOptions, TargetLanguage, generate};

fn main() {
    println!("cargo:rerun-if-changed=src/backend");
    println!("cargo:rerun-if-changed=src/desktop/ffi");
    println!("cargo:rerun-if-changed=Cargo.toml");

    let manifest_dir =
        PathBuf::from(std::env::var_os("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR unset"));
    let ffi_dir = manifest_dir.join("src/desktop/ffi");
    let out_root =
        std::env::temp_dir().join(format!("mink-uniffi-bindings-{}", std::process::id()));

    fs::create_dir_all(&out_root).expect("create UniFFI temp output directory");

    for (domain, crate_name) in discover_domains(&manifest_dir) {
        let out_dir = out_root.join(&domain);
        fs::create_dir_all(&out_dir).expect("create per-domain UniFFI temp directory");

        generate(GenerateOptions {
            languages: vec![TargetLanguage::Swift],
            source: format!("src:{crate_name}").into(),
            out_dir: out_dir.to_string_lossy().into_owned().into(),
            ..Default::default()
        })
        .unwrap_or_else(|error| {
            panic!("failed to generate UniFFI bindings for {crate_name}: {error:#}")
        });

        let include_dir = ffi_dir.join("c").join(&domain).join("include");
        fs::create_dir_all(&include_dir).expect("create generated header directory");

        let stub = ffi_dir.join("c").join(&domain).join("ffi.c");
        if !stub.exists() {
            fs::write(
                &stub,
                format!(
                    "#include \"mink_{domain}FFI.h\"\n\n\
                     /* Exists so Xcode produces an object file for the Clang target. */\n"
                ),
            )
            .unwrap_or_else(|error| {
                panic!("failed to write {}: {error}", stub.display())
            });
        }

        copy_if_changed(
            &out_dir.join(format!("mink_{domain}FFI.h")),
            &include_dir.join(format!("mink_{domain}FFI.h")),
        );
        copy_if_changed(
            &out_dir.join(format!("mink_{domain}FFI.modulemap")),
            &include_dir.join("module.modulemap"),
        );
        copy_if_changed(
            &out_dir.join(format!("mink_{domain}.swift")),
            &ffi_dir.join(format!("{domain}.swift")),
        );
    }

    let _ = fs::remove_dir_all(&out_root);
}

/// Discovers domain crates by convention: `src/backend/<domain>/Cargo.toml`
/// with package name `mink-<domain>` and an `uniffi` dependency.
fn discover_domains(manifest_dir: &Path) -> Vec<(String, String)> {
    let backend_dir = manifest_dir.join("src/backend");
    let mut domains = Vec::new();

    let entries = fs::read_dir(&backend_dir).unwrap_or_else(|error| {
        panic!("failed to read {}: {error}", backend_dir.display())
    });
    for entry in entries {
        let entry = entry.expect("read backend directory entry");
        let path = entry.path();
        if !path.is_dir() {
            continue;
        }
        let Some(domain) = entry.file_name().to_str().map(str::to_owned) else {
            continue;
        };
        let manifest_path = path.join("Cargo.toml");
        if !manifest_path.is_file() {
            continue;
        }
        let manifest = fs::read_to_string(&manifest_path).unwrap_or_default();
        if !manifest.contains("uniffi") {
            continue;
        }
        let crate_name = format!("mink-{domain}");
        if !manifest.contains(&format!("name = \"{crate_name}\"")) {
            println!(
                "cargo:warning=skipping src/backend/{domain}: expected package name `{crate_name}`"
            );
            continue;
        }
        domains.push((domain, crate_name));
    }
    domains.sort();

    let root_manifest = fs::read_to_string(manifest_dir.join("Cargo.toml")).unwrap_or_default();
    let root_lib =
        fs::read_to_string(manifest_dir.join("src/backend/lib.rs")).unwrap_or_default();
    for (domain, crate_name) in &domains {
        if !root_manifest.contains(&format!("{crate_name} =")) {
            println!(
                "cargo:warning=domain `{crate_name}` is not in root Cargo.toml [dependencies]; \
                 add: {crate_name} = {{ path = \"src/backend/{domain}\" }}"
            );
        }
        if !root_lib.contains(&format!("mink_{domain}::uniffi_reexport_scaffolding!()")) {
            println!(
                "cargo:warning=domain `{crate_name}` is not linked in src/backend/lib.rs; \
                 add: mink_{domain}::uniffi_reexport_scaffolding!();"
            );
        }
    }

    domains
}

/// Copies `src` to `dst` only when the content differs, so Cargo/Xcode builds
/// don't see spurious file changes and recompile unchanged Swift/Clang targets.
fn copy_if_changed(src: &Path, dst: &Path) {
    let bytes = fs::read(src).unwrap_or_else(|error| {
        panic!("failed to read generated binding {}: {error}", src.display())
    });
    if fs::read(dst).ok().as_deref() == Some(bytes.as_slice()) {
        return;
    }
    fs::write(dst, bytes)
        .unwrap_or_else(|error| panic!("failed to write {}: {error}", dst.display()));
}
