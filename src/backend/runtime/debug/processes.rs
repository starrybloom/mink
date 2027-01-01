//! Local process discovery, `.NET` runtime detection, architecture probing,
//! and pre-attach verification (#117).

use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::io::Read;
use std::os::unix::fs::FileTypeExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{LazyLock, Mutex};

use crate::debug::diagnostics_ipc::probe_diagnostic_socket;
use crate::debug::model::LocalProcessInfo;

const DIAGNOSTIC_SOCKET_PREFIX: &str = "dotnet-diagnostic-";
const DIAGNOSTIC_SOCKET_SUFFIX: &str = "-socket";
const PS_ALL_ARGS: [&str; 2] = ["-axo", "pid=,user=,comm=,args="];
const MAX_MACHO_HEADER_BYTES: usize = 8192;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParsedProcess {
    pub pid: u32,
    pub user: String,
    pub comm: String,
    pub args: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ProcessSort {
    #[default]
    Name,
    Pid,
    DotnetFirst,
}

static ARCH_CACHE: LazyLock<Mutex<HashMap<PathBuf, String>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

// ---------------------------------------------------------------------------
// Pure `ps` parsing
// ---------------------------------------------------------------------------

/// Parses `ps -axo pid=,user=,comm=,args=` output while preserving spaces in
/// executable paths and arguments.
pub fn parse_ps_output(output: &str) -> Vec<ParsedProcess> {
    let mut processes = Vec::new();
    for line in output.lines() {
        let line = line.trim_start();
        if line.is_empty() {
            continue;
        }
        let (pid_token, rest) = split_token(line);
        let Ok(pid) = pid_token.parse::<u32>() else {
            continue;
        };
        let rest = rest.trim_start();
        if rest.is_empty() {
            continue;
        }
        let (user_token, rest) = split_token(rest);
        if user_token.is_empty() {
            continue;
        }
        let rest = rest.trim_start();
        if rest.is_empty() {
            continue;
        }
        let (comm, args) = split_comm_and_args(rest);
        processes.push(ParsedProcess {
            pid,
            user: user_token.to_string(),
            comm,
            args,
        });
    }
    processes
}

fn split_token(input: &str) -> (&str, &str) {
    match input.find(char::is_whitespace) {
        Some(index) => (&input[..index], &input[index..]),
        None => (input, ""),
    }
}

fn split_comm_and_args(rest: &str) -> (String, String) {
    let bytes = rest.as_bytes();
    // macOS `ps` pads/truncates `comm` to 16 bytes when `args` is also
    // requested. A padded field is followed by a separator space; truncated
    // 16-byte values are followed by a single separator and start `args`.
    if bytes.len() >= 16 {
        let field = &rest[..16];
        let comm = field.trim_end();
        if !comm.is_empty() && field.ends_with(' ') {
            let args = rest[16..].trim_start();
            return (comm.to_string(), args.trim_end().to_string());
        }
        if bytes.len() > 16 && bytes[16] == b' ' {
            let args = &rest[17..];
            if !comm.is_empty() && (args.is_empty() || args.starts_with(comm)) {
                return (comm.to_string(), args.trim_end().to_string());
            }
        }
    }
    // Untruncated argument: `args` starts with `comm`, so pick the longest
    // prefix ending at a space whose following text starts with it.
    let mut best: Option<(String, String)> = None;
    for (index, byte) in bytes.iter().enumerate() {
        if *byte != b' ' || index == 0 {
            continue;
        }
        let comm = rest[..index].trim_end();
        if comm.is_empty() {
            continue;
        }
        let args = &rest[index + 1..];
        if args.is_empty() || args.starts_with(comm) {
            let replace = best
                .as_ref()
                .is_none_or(|(existing, _)| comm.len() > existing.len());
            if replace {
                best = Some((comm.to_string(), args.trim_end().to_string()));
            }
        }
    }
    if let Some(parsed) = best {
        return parsed;
    }
    let trimmed = rest.trim();
    (trimmed.to_string(), trimmed.to_string())
}

// ---------------------------------------------------------------------------
// .NET diagnostic socket discovery
// ---------------------------------------------------------------------------

/// Directories scanned for `.NET` CLR diagnostic sockets: `$TMPDIR` and `/tmp`.
pub fn default_socket_dirs() -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    for candidate in [std::env::temp_dir(), PathBuf::from("/tmp")] {
        if !dirs.iter().any(|existing: &PathBuf| existing == &candidate) {
            dirs.push(candidate);
        }
    }
    dirs
}

/// Scans the injected directories once for
/// `dotnet-diagnostic-<pid>-<disambiguation>-socket` entries and keeps only
/// sockets a live listener accepts for the matching PID (#964).
pub fn diagnostic_socket_map_in(dirs: &[PathBuf]) -> BTreeMap<u32, PathBuf> {
    let mut candidates: BTreeMap<u32, Vec<PathBuf>> = BTreeMap::new();
    let mut scanned_dirs: Vec<&Path> = Vec::new();
    for dir in dirs {
        if scanned_dirs.contains(&dir.as_path()) {
            continue;
        }
        scanned_dirs.push(dir.as_path());
        let Ok(entries) = fs::read_dir(dir) else {
            continue;
        };
        for entry in entries.flatten() {
            let file_name = entry.file_name();
            let Some(name) = file_name.to_str() else {
                continue;
            };
            let Some(pid) = parse_diagnostic_socket_name(name) else {
                continue;
            };
            if !entry.file_type().is_ok_and(|file_type| file_type.is_socket()) {
                continue;
            }
            candidates.entry(pid).or_default().push(entry.path());
        }
    }
    let mut sockets = BTreeMap::new();
    for (pid, mut paths) in candidates {
        if !process_is_running(pid) {
            continue;
        }
        paths.sort();
        if let Some(path) = paths
            .into_iter()
            .find(|path| probe_diagnostic_socket(path).is_ok())
        {
            sockets.insert(pid, path);
        }
    }
    sockets
}

fn process_is_running(pid: u32) -> bool {
    if pid == 0 || pid > i32::MAX as u32 {
        return false;
    }
    // A signal-0 probe avoids connecting to leftover sockets whose PID is gone.
    let result = unsafe { libc::kill(pid as i32, 0) };
    result == 0 || std::io::Error::last_os_error().raw_os_error() == Some(libc::EPERM)
}

pub fn find_diagnostic_sockets(dirs: &[PathBuf]) -> BTreeMap<u32, PathBuf> {
    diagnostic_socket_map_in(dirs)
}

pub fn parse_diagnostic_socket_name(name: &str) -> Option<u32> {
    let inner = name
        .strip_prefix(DIAGNOSTIC_SOCKET_PREFIX)?
        .strip_suffix(DIAGNOSTIC_SOCKET_SUFFIX)?;
    let (pid, disambiguation) = inner.split_once('-')?;
    if pid.is_empty() || disambiguation.is_empty() || disambiguation.starts_with('-') {
        return None;
    }
    pid.parse::<u32>().ok()
}

// ---------------------------------------------------------------------------
// Mach-O architecture detection
// ---------------------------------------------------------------------------

const MH_MAGIC: u32 = 0xfeed_face;
const MH_CIGAM: u32 = 0xcefa_edfe;
const MH_MAGIC_64: u32 = 0xfeed_facf;
const MH_CIGAM_64: u32 = 0xcffa_edfe;
const FAT_MAGIC: u32 = 0xcafe_babe;
const FAT_CIGAM: u32 = 0xbeba_feca;
const FAT_MAGIC_64: u32 = 0xcafe_babf;
const FAT_CIGAM_64: u32 = 0xbfba_feca;
const CPU_TYPE_X86: u32 = 7;
const CPU_TYPE_X86_64: u32 = 0x0100_0007;
const CPU_TYPE_ARM: u32 = 12;
const CPU_TYPE_ARM64: u32 = 0x0100_000c;

fn cpu_type_architecture(cpu_type: u32) -> Option<&'static str> {
    match cpu_type {
        CPU_TYPE_ARM64 | CPU_TYPE_ARM => Some("arm64"),
        CPU_TYPE_X86_64 | CPU_TYPE_X86 => Some("x86_64"),
        _ => None,
    }
}

fn host_architecture_static() -> &'static str {
    match std::env::consts::ARCH {
        "aarch64" | "arm64" => "arm64",
        "x86_64" => "x86_64",
        _ => "x86_64",
    }
}

pub fn host_architecture() -> String {
    host_architecture_static().to_string()
}

/// Detects `arm64`/`x86_64` from Mach-O (thin or universal/fat) header bytes.
pub fn parse_macho_architecture(bytes: &[u8]) -> Option<&'static str> {
    if bytes.len() < 8 {
        return None;
    }
    let magic = u32::from_be_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]);
    match magic {
        MH_MAGIC_64 | MH_MAGIC => {
            let cpu = u32::from_be_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]);
            cpu_type_architecture(cpu)
        }
        MH_CIGAM_64 | MH_CIGAM => {
            let cpu = u32::from_le_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]);
            cpu_type_architecture(cpu)
        }
        FAT_MAGIC | FAT_MAGIC_64 | FAT_CIGAM | FAT_CIGAM_64 => {
            let little_endian = matches!(magic, FAT_CIGAM | FAT_CIGAM_64);
            let read_u32 = |offset: usize| -> Option<u32> {
                let slice = bytes.get(offset..offset + 4)?;
                Some(if little_endian {
                    u32::from_le_bytes([slice[0], slice[1], slice[2], slice[3]])
                } else {
                    u32::from_be_bytes([slice[0], slice[1], slice[2], slice[3]])
                })
            };
            let slice_64 = matches!(magic, FAT_MAGIC_64 | FAT_CIGAM_64);
            let arch_size = if slice_64 { 32usize } else { 20usize };
            let count = read_u32(4)? as usize;
            let host = host_architecture_static();
            let mut first = None;
            for index in 0..count {
                let offset = 8usize.checked_add(index.checked_mul(arch_size)?)?;
                let cpu = read_u32(offset)?;
                let Some(architecture) = cpu_type_architecture(cpu) else {
                    continue;
                };
                if architecture == host {
                    return Some(architecture);
                }
                if first.is_none() {
                    first = Some(architecture);
                }
            }
            first
        }
        _ => None,
    }
}

/// Returns the architecture of an executable path, cached per path so process
/// listing stays fast.
pub fn architecture_for_path(path: &Path) -> String {
    if let Some(cached) = ARCH_CACHE
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .get(path)
        .cloned()
    {
        return cached;
    }
    let detected = (|| -> Option<&'static str> {
        let file = fs::File::open(path).ok()?;
        let mut header = Vec::new();
        file.take(MAX_MACHO_HEADER_BYTES as u64)
            .read_to_end(&mut header)
            .ok()?;
        parse_macho_architecture(&header)
    })()
    .unwrap_or_else(host_architecture_static)
    .to_string();
    ARCH_CACHE
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .insert(path.to_path_buf(), detected.clone());
    detected
}

// ---------------------------------------------------------------------------
// Process list assembly, filtering, and live queries
// ---------------------------------------------------------------------------

pub fn is_dotnet_heuristic(process: &ParsedProcess) -> bool {
    let comm = process.comm.trim().to_lowercase();
    let comm_base = Path::new(&comm)
        .file_name()
        .map(|name| name.to_string_lossy().to_lowercase())
        .unwrap_or_else(|| comm.clone());
    if comm_base == "dotnet" || comm_base == "dotnet.exe" || comm.ends_with(".dll") {
        return true;
    }
    let args = process.args.trim().to_lowercase();
    if args.is_empty() {
        return false;
    }
    let first = args.split_whitespace().next().unwrap_or("");
    let first_base = Path::new(first)
        .file_name()
        .map(|name| name.to_string_lossy().to_lowercase())
        .unwrap_or_else(|| first.to_string());
    if first_base == "dotnet" || first_base == "dotnet.exe" {
        return true;
    }
    args.split_whitespace()
        .any(|token| token.ends_with(".dll") || token.contains(".dll\"") || token.contains(".dll'"))
}

pub fn fallback_process_name(process: &ParsedProcess) -> String {
    let comm = process.comm.trim();
    if !comm.is_empty() && !comm.ends_with('/') {
        if let Some(name) = Path::new(comm).file_name()
            && !name.is_empty()
        {
            return name.to_string_lossy().into_owned();
        }
        return comm.to_string();
    }
    if let Some(first) = process.args.split_whitespace().next()
        && let Some(name) = Path::new(first).file_name()
        && !name.is_empty()
    {
        return name.to_string_lossy().into_owned();
    }
    comm.to_string()
}

pub fn build_process_infos(
    parsed: &[ParsedProcess],
    sockets: &BTreeMap<u32, PathBuf>,
    resolver: &dyn Fn(&ParsedProcess) -> (String, String),
) -> Vec<LocalProcessInfo> {
    parsed
        .iter()
        .map(|process| {
            let (resolved_name, resolved_arch) = resolver(process);
            let name = resolved_name.trim();
            let name = if name.is_empty() {
                fallback_process_name(process)
            } else {
                name.to_string()
            };
            let arch = resolved_arch.trim();
            let architecture = if arch.is_empty() {
                host_architecture()
            } else {
                arch.to_string()
            };
            let socket = sockets.get(&process.pid).cloned();
            let command_line = if process.args.trim().is_empty() {
                process.comm.trim().to_string()
            } else {
                process.args.trim().to_string()
            };
            LocalProcessInfo {
                pid: process.pid,
                name,
                command_line,
                architecture,
                is_dotnet: socket.is_some() || is_dotnet_heuristic(process),
                diagnostic_socket_path: socket.map(|path| path.to_string_lossy().into_owned()),
                user: process.user.clone(),
            }
        })
        .collect()
}

pub fn filter_processes(
    mut processes: Vec<LocalProcessInfo>,
    dotnet_only: bool,
    search_query: &str,
    sort: ProcessSort,
) -> Vec<LocalProcessInfo> {
    if dotnet_only {
        processes.retain(|process| process.is_dotnet);
    }
    let needle = search_query.trim().to_lowercase();
    if !needle.is_empty() {
        processes.retain(|process| {
            process.name.to_lowercase().contains(&needle)
                || process.command_line.to_lowercase().contains(&needle)
                || process.user.to_lowercase().contains(&needle)
                || process.architecture.to_lowercase().contains(&needle)
                || process.pid.to_string().contains(&needle)
        });
    }
    processes.sort_by(|a, b| match sort {
        ProcessSort::Name => a
            .name
            .to_lowercase()
            .cmp(&b.name.to_lowercase())
            .then(a.pid.cmp(&b.pid)),
        ProcessSort::Pid => a.pid.cmp(&b.pid),
        ProcessSort::DotnetFirst => (!a.is_dotnet)
            .cmp(&(!b.is_dotnet))
            .then(a.name.to_lowercase().cmp(&b.name.to_lowercase()))
            .then(a.pid.cmp(&b.pid)),
    });
    processes
}

pub fn list_processes() -> Result<Vec<LocalProcessInfo>, String> {
    list_processes_filtered(false, "", ProcessSort::Pid)
}

pub fn list_processes_filtered(
    dotnet_only: bool,
    search_query: &str,
    sort: ProcessSort,
) -> Result<Vec<LocalProcessInfo>, String> {
    let output = run_ps(&PS_ALL_ARGS, None)?;
    let parsed = parse_ps_output(&output);
    let sockets = diagnostic_socket_map_in(&default_socket_dirs());
    let processes = build_process_infos(&parsed, &sockets, &live_process_resolver);
    Ok(filter_processes(processes, dotnet_only, search_query, sort))
}

fn run_ps(args: &[&str], pid: Option<u32>) -> Result<String, String> {
    let mut command = Command::new("ps");
    if let Some(pid) = pid {
        command.arg("-p").arg(pid.to_string());
    }
    command.args(args);
    let output = command
        .output()
        .map_err(|error| format!("Could not list local processes: {error}"))?;
    if !output.status.success() && pid.is_none() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        return Err(format!(
            "Could not list local processes (ps exited with {}): {}",
            output.status,
            stderr.trim()
        ));
    }
    Ok(String::from_utf8_lossy(&output.stdout).into_owned())
}

fn live_process_resolver(process: &ParsedProcess) -> (String, String) {
    let executable = executable_path_for_pid(process.pid).or_else(|| {
        let comm = process.comm.trim();
        if comm.starts_with('/') && Path::new(comm).is_file() {
            Some(PathBuf::from(comm))
        } else {
            None
        }
    });
    let name = executable
        .as_deref()
        .and_then(|path| path.file_name())
        .map(|name| name.to_string_lossy().into_owned())
        .filter(|name| !name.is_empty())
        .unwrap_or_else(|| fallback_process_name(process));
    let architecture = executable
        .as_deref()
        .map(architecture_for_path)
        .unwrap_or_else(host_architecture);
    (name, architecture)
}

pub fn executable_path_for_pid(pid: u32) -> Option<PathBuf> {
    executable_path_for_pid_impl(pid)
}

#[cfg(target_os = "macos")]
fn executable_path_for_pid_impl(pid: u32) -> Option<PathBuf> {
    let mut buffer = [0u8; 4096];
    let written = unsafe {
        libc::proc_pidpath(
            pid as libc::c_int,
            buffer.as_mut_ptr() as *mut libc::c_void,
            buffer.len() as u32,
        )
    };
    if written <= 0 {
        return None;
    }
    let bytes = &buffer[..written as usize];
    let end = bytes
        .iter()
        .position(|byte| *byte == 0)
        .unwrap_or(bytes.len());
    if end == 0 {
        return None;
    }
    Some(PathBuf::from(
        String::from_utf8_lossy(&bytes[..end]).into_owned(),
    ))
}

#[cfg(not(target_os = "macos"))]
fn executable_path_for_pid_impl(_pid: u32) -> Option<PathBuf> {
    None
}

// ---------------------------------------------------------------------------
// Pre-attach verification
// ---------------------------------------------------------------------------

/// Immediately rechecks that `pid` is still alive and accessible, refreshes
/// its process metadata, and returns an actionable error otherwise.
pub fn verify_process_attachable(pid: u32) -> Result<LocalProcessInfo, String> {
    if pid == 0 || pid > i32::MAX as u32 {
        return Err(format!("Invalid process ID {pid}."));
    }
    let result = unsafe { libc::kill(pid as i32, 0) };
    if result != 0 {
        let error = std::io::Error::last_os_error();
        return Err(match error.raw_os_error() {
            Some(libc::ESRCH) => format!("Process exited before attaching (PID {pid})."),
            Some(libc::EPERM) => format!("Permission denied for process {pid}."),
            _ => format!("Could not check process {pid}: {error}"),
        });
    }
    let output = run_ps(&["-o", "pid=,user=,comm=,args="], Some(pid))?;
    let parsed = parse_ps_output(&output);
    let Some(process) = parsed.into_iter().find(|process| process.pid == pid) else {
        return Err(format!("Process exited before attaching (PID {pid})."));
    };
    let sockets = diagnostic_socket_map_in(&default_socket_dirs());
    build_process_infos(
        std::slice::from_ref(&process),
        &sockets,
        &live_process_resolver,
    )
    .into_iter()
    .next()
    .ok_or_else(|| format!("Process exited before attaching (PID {pid})."))
}
