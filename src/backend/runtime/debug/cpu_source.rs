//! Verified CPU frame source resolution (#833).
//!
//! Resolution uses only EventPipe-retained module/method identity, the exact
//! module PE at the recorded IL path, and a matching Portable PDB. It never
//! reads symbols on the sampling path or guesses by filename/method name.

use std::fs;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

use crate::debug::model::{
    CpuFrameSourceLocation, CpuFrameSourceUnavailableReason,
};

/// Managed PDB identity recorded by `ModuleLoad` for one loaded module.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ManagedPdbInfo {
    pub signature: [u8; 16],
    pub age: u32,
    pub build_path: Option<String>,
}

/// Managed PDB identity joined to the full IL path for resolution.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ModulePdbIdentity {
    pub il_path: String,
    pub managed_pdb_signature: [u8; 16],
    pub managed_pdb_age: u32,
    pub managed_pdb_build_path: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct FileStamp {
    pub len: u64,
    pub modified: Option<SystemTime>,
}

impl FileStamp {
    pub fn read(path: &Path) -> Option<Self> {
        let metadata = fs::metadata(path).ok()?;
        Some(Self {
            len: metadata.len(),
            modified: metadata.modified().ok(),
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ResolvedSource {
    pub location: CpuFrameSourceLocation,
    pub pdb_path: PathBuf,
    pub dll_stamp: FileStamp,
    pub pdb_stamp: FileStamp,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct SourceLookupError {
    pub reason: CpuFrameSourceUnavailableReason,
    pub message: String,
}

fn error(reason: CpuFrameSourceUnavailableReason, message: impl Into<String>) -> SourceLookupError {
    SourceLookupError {
        reason,
        message: message.into(),
    }
}

#[derive(Debug, Clone)]
struct CodeViewInfo {
    guid: [u8; 16],
    age: u32,
    path: Option<String>,
}

struct PeInfo {
    module_mvid: [u8; 16],
    codeview: Option<CodeViewInfo>,
    embedded_portable_pdb: bool,
    rows: [u32; 64],
    method_def_count: u32,
}

struct Section {
    virtual_address: u32,
    virtual_size: u32,
    raw_pointer: u32,
    raw_size: u32,
}

struct TableHeader {
    heap_sizes: u8,
    rows: [u32; 64],
    data_start: usize,
}

struct MetadataStreams<'a> {
    bytes: &'a [u8],
    streams: Vec<(String, usize, usize)>,
}

impl<'a> MetadataStreams<'a> {
    fn get(&self, name: &str) -> Option<&'a [u8]> {
        let (_, start, size) = self.streams.iter().find(|(stream, _, _)| stream == name)?;
        self.bytes.get(*start..start.checked_add(*size)?)
    }
}

fn read_u16(bytes: &[u8], offset: usize) -> Option<u16> {
    let slice = bytes.get(offset..offset.checked_add(2)?)?;
    Some(u16::from_le_bytes([slice[0], slice[1]]))
}

fn read_u32(bytes: &[u8], offset: usize) -> Option<u32> {
    let slice = bytes.get(offset..offset.checked_add(4)?)?;
    Some(u32::from_le_bytes([slice[0], slice[1], slice[2], slice[3]]))
}

fn read_u64(bytes: &[u8], offset: usize) -> Option<u64> {
    let slice = bytes.get(offset..offset.checked_add(8)?)?;
    let mut array = [0u8; 8];
    array.copy_from_slice(slice);
    Some(u64::from_le_bytes(array))
}

fn read_index(bytes: &[u8], offset: usize, size: usize) -> Option<u32> {
    match size {
        2 => read_u16(bytes, offset).map(u32::from),
        4 => read_u32(bytes, offset),
        _ => None,
    }
}

fn metadata_index_size(rows: &[u32; 64], table: usize) -> usize {
    if rows.get(table).copied().unwrap_or(0) > 0xffff {
        4
    } else {
        2
    }
}

fn parse_metadata_streams(bytes: &[u8]) -> Result<MetadataStreams<'_>, String> {
    if bytes.len() < 16 || &bytes[..4] != b"BSJB" {
        return Err("missing CLI metadata header".to_string());
    }
    let version_len = read_u32(bytes, 12).ok_or("truncated metadata version")? as usize;
    let mut position = 16usize
        .checked_add(version_len)
        .ok_or("metadata version length overflow")?;
    if position
        .checked_add(4)
        .is_none_or(|end| end > bytes.len())
    {
        return Err("truncated metadata stream header".to_string());
    }
    let stream_count = read_u16(bytes, position + 2).ok_or("truncated stream count")? as usize;
    if stream_count > 64 {
        return Err("implausible metadata stream count".to_string());
    }
    position += 4;
    let mut streams = Vec::with_capacity(stream_count);
    for _ in 0..stream_count {
        let offset = read_u32(bytes, position).ok_or("truncated stream offset")? as usize;
        let size = read_u32(bytes, position + 4).ok_or("truncated stream size")? as usize;
        position = position
            .checked_add(8)
            .ok_or("metadata stream header overflow")?;
        let name_start = position;
        let name_end = bytes
            .get(name_start..)
            .ok_or("truncated stream name")?
            .iter()
            .take(64)
            .position(|&byte| byte == 0)
            .ok_or("unterminated stream name")?;
        let name = String::from_utf8_lossy(&bytes[name_start..name_start + name_end]).into_owned();
        position = name_start + name_end + 1;
        position = (position + 3) & !3;
        let end = offset
            .checked_add(size)
            .ok_or("metadata stream range overflow")?;
        if end > bytes.len() {
            return Err(format!("metadata stream {name} is out of bounds"));
        }
        streams.push((name, offset, size));
    }
    Ok(MetadataStreams { bytes, streams })
}

fn parse_table_header(stream: &[u8]) -> Result<TableHeader, String> {
    if stream.len() < 24 {
        return Err("truncated metadata table stream".to_string());
    }
    let heap_sizes = stream[6];
    let valid = read_u64(stream, 8).ok_or("truncated table valid mask")?;
    let mut position = 24usize;
    let mut rows = [0u32; 64];
    for (table, slot) in rows.iter_mut().enumerate() {
        if valid & (1u64 << table) != 0 {
            *slot = read_u32(stream, position).ok_or("truncated table row count")?;
            position += 4;
        }
    }
    Ok(TableHeader {
        heap_sizes,
        rows,
        data_start: position,
    })
}

fn rva_to_offset(
    sections: &[Section],
    file_len: usize,
    rva: u32,
    size: u32,
) -> Option<usize> {
    let size = usize::try_from(size).ok()?;
    for section in sections {
        let span = section.virtual_size.max(section.raw_size);
        let end = section
            .virtual_address
            .checked_add(span)?;
        if rva < section.virtual_address || rva >= end {
            continue;
        }
        let delta = (rva - section.virtual_address) as usize;
        let available_raw = section.raw_size as usize;
        if delta.checked_add(size)? > available_raw {
            continue;
        }
        let offset = (section.raw_pointer as usize).checked_add(delta)?;
        let end = offset.checked_add(size)?;
        if end <= file_len {
            return Some(offset);
        }
    }
    None
}

fn parse_pe(bytes: &[u8]) -> Result<PeInfo, String> {
    if bytes.len() < 0x40 || &bytes[..2] != b"MZ" {
        return Err("not a PE image".to_string());
    }
    let pe_offset = read_u32(bytes, 0x3c).ok_or("truncated DOS header")? as usize;
    if bytes.get(pe_offset..pe_offset.saturating_add(4)) != Some(b"PE\0\0") {
        return Err("missing PE signature".to_string());
    }
    let coff = pe_offset.checked_add(4).ok_or("PE header overflow")?;
    let section_count = read_u16(bytes, coff + 2).ok_or("truncated COFF header")? as usize;
    let optional_size = read_u16(bytes, coff + 16).ok_or("truncated COFF header")? as usize;
    let optional = coff.checked_add(20).ok_or("PE header overflow")?;
    let optional_end = optional
        .checked_add(optional_size)
        .ok_or("optional header overflow")?;
    if optional_end > bytes.len() {
        return Err("truncated PE optional header".to_string());
    }
    let magic = read_u16(bytes, optional).ok_or("truncated optional header")?;
    let (number_of_directories, directories_start) = match magic {
        0x10b => (read_u32(bytes, optional + 92), optional + 96),
        0x20b => (read_u32(bytes, optional + 108), optional + 112),
        _ => return Err("unsupported PE optional header".to_string()),
    };
    let number_of_directories = number_of_directories.unwrap_or(0) as usize;
    let directories_end = directories_start
        .checked_add(number_of_directories.saturating_mul(8))
        .ok_or("data directory overflow")?;
    if directories_start > optional_end || directories_end > optional_end {
        return Err("truncated PE data directories".to_string());
    }
    let data_directory = |index: usize| -> Option<(u32, u32)> {
        if index >= number_of_directories {
            return None;
        }
        let offset = directories_start + index * 8;
        Some((read_u32(bytes, offset)?, read_u32(bytes, offset + 4)?))
    };

    let section_table = optional_end;
    let sections_end = section_table
        .checked_add(section_count.checked_mul(40).ok_or("section overflow")?)
        .ok_or("section table overflow")?;
    if sections_end > bytes.len() {
        return Err("truncated PE section table".to_string());
    }
    let mut sections = Vec::with_capacity(section_count);
    for index in 0..section_count {
        let header = section_table + index * 40;
        sections.push(Section {
            virtual_size: read_u32(bytes, header + 8).ok_or("truncated section")?,
            virtual_address: read_u32(bytes, header + 12).ok_or("truncated section")?,
            raw_size: read_u32(bytes, header + 16).ok_or("truncated section")?,
            raw_pointer: read_u32(bytes, header + 20).ok_or("truncated section")?,
        });
    }

    let mut codeview = None;
    let mut embedded_portable_pdb = false;
    if let Some((debug_rva, debug_size)) = data_directory(6)
        && debug_rva != 0
        && debug_size >= 28
        && let Some(debug_offset) = rva_to_offset(&sections, bytes.len(), debug_rva, debug_size)
    {
        let entry_count = (debug_size as usize) / 28;
        for index in 0..entry_count {
            let entry = debug_offset + index * 28;
            let data_type = read_u32(bytes, entry + 12).unwrap_or(0);
            let size = read_u32(bytes, entry + 16).unwrap_or(0);
            let address = read_u32(bytes, entry + 20).unwrap_or(0);
            let pointer = read_u32(bytes, entry + 24).unwrap_or(0);
            if data_type == 17 {
                embedded_portable_pdb = true;
                continue;
            }
            if data_type != 2 || size < 24 {
                continue;
            }
            let data_offset = if pointer != 0 {
                Some(pointer as usize)
            } else {
                rva_to_offset(&sections, bytes.len(), address, size)
            };
            let Some(data_offset) = data_offset else {
                continue;
            };
            let Some(data) = bytes.get(data_offset..data_offset.saturating_add(size as usize))
            else {
                continue;
            };
            if &data[..4] != b"RSDS" {
                continue;
            }
            let mut guid = [0u8; 16];
            guid.copy_from_slice(&data[4..20]);
            let age = read_u32(data, 20).unwrap_or(0);
            let path_bytes = &data[24..];
            let path_end = path_bytes
                .iter()
                .position(|&byte| byte == 0)
                .unwrap_or(path_bytes.len());
            let path = String::from_utf8_lossy(&path_bytes[..path_end])
                .trim()
                .to_string();
            codeview = Some(CodeViewInfo {
                guid,
                age,
                path: if path.is_empty() { None } else { Some(path) },
            });
            break;
        }
    }

    let Some((cli_rva, cli_size)) = data_directory(14) else {
        return Err("PE has no CLI header".to_string());
    };
    if cli_rva == 0 || cli_size < 20 {
        return Err("PE CLI header is missing or invalid".to_string());
    }
    let cli_offset = rva_to_offset(&sections, bytes.len(), cli_rva, cli_size)
        .ok_or("PE CLI header is out of bounds")?;
    let metadata_rva = read_u32(bytes, cli_offset + 8).ok_or("truncated CLI header")?;
    let metadata_size = read_u32(bytes, cli_offset + 12).ok_or("truncated CLI header")?;
    if metadata_rva == 0 || metadata_size == 0 {
        return Err("PE has no CLI metadata".to_string());
    }
    let metadata_offset = rva_to_offset(&sections, bytes.len(), metadata_rva, metadata_size)
        .ok_or("CLI metadata is out of bounds")?;
    let metadata_end = metadata_offset
        .checked_add(metadata_size as usize)
        .ok_or("CLI metadata range overflow")?;
    let metadata = bytes
        .get(metadata_offset..metadata_end)
        .ok_or("CLI metadata is truncated")?;
    let streams = parse_metadata_streams(metadata)?;
    let tables = streams
        .get("#~")
        .or_else(|| streams.get("#-"))
        .ok_or("CLI metadata has no table stream")?;
    let header = parse_table_header(tables)?;
    if header.rows[0] == 0 {
        return Err("CLI metadata has no Module row".to_string());
    }
    let string_size = if header.heap_sizes & 0x01 != 0 { 4 } else { 2 };
    let guid_size = if header.heap_sizes & 0x02 != 0 { 4 } else { 2 };
    let module_row_size = 2usize
        .checked_add(string_size)
        .and_then(|size| size.checked_add(guid_size * 3))
        .ok_or("Module row size overflow")?;
    if header
        .data_start
        .checked_add(module_row_size)
        .is_none_or(|end| end > tables.len())
    {
        return Err("truncated Module table".to_string());
    }
    let mvid_index = read_index(
        tables,
        header.data_start + 2 + string_size,
        guid_size,
    )
    .ok_or("truncated Module MVID index")?;
    if mvid_index == 0 {
        return Err("Module MVID is missing".to_string());
    }
    let guid_heap = streams.get("#GUID").ok_or("CLI metadata has no GUID heap")?;
    let guid_start = (mvid_index as usize - 1)
        .checked_mul(16)
        .ok_or("MVID offset overflow")?;
    let guid_bytes = guid_heap
        .get(guid_start..guid_start.checked_add(16).ok_or("MVID overflow")?)
        .ok_or("Module MVID is out of bounds")?;
    let mut module_mvid = [0u8; 16];
    module_mvid.copy_from_slice(guid_bytes);
    let method_def_count = header.rows[6];
    Ok(PeInfo {
        module_mvid,
        codeview,
        embedded_portable_pdb,
        rows: header.rows,
        method_def_count,
    })
}

pub(crate) fn read_module_mvid(path: &Path) -> Result<[u8; 16], String> {
    let bytes = fs::read(path).map_err(|error| format!("reading {}: {error}", path.display()))?;
    Ok(parse_pe(&bytes)?.module_mvid)
}

fn hex_bytes(bytes: &[u8; 16]) -> String {
    let mut out = String::with_capacity(32);
    for byte in bytes {
        use std::fmt::Write as _;
        let _ = write!(&mut out, "{byte:02x}");
    }
    out
}

fn read_compressed_uint(bytes: &[u8], position: usize) -> Result<(u32, usize), String> {
    let first = *bytes.get(position).ok_or("truncated compressed integer")?;
    if first & 0x80 == 0 {
        return Ok((u32::from(first), position + 1));
    }
    if first & 0xc0 == 0x80 {
        let second = *bytes
            .get(position + 1)
            .ok_or("truncated compressed integer")?;
        return Ok((
            (u32::from(first & 0x3f) << 8) | u32::from(second),
            position + 2,
        ));
    }
    if first & 0xe0 == 0xc0 {
        let slice = bytes
            .get(position..position + 4)
            .ok_or("truncated compressed integer")?;
        return Ok((
            (u32::from(first & 0x1f) << 24)
                | (u32::from(slice[1]) << 16)
                | (u32::from(slice[2]) << 8)
                | u32::from(slice[3]),
            position + 4,
        ));
    }
    Err("invalid compressed integer".to_string())
}

fn read_compressed_signed_int(bytes: &[u8], position: usize) -> Result<(i32, usize), String> {
    let (value, next) = read_compressed_uint(bytes, position)?;
    let bytes_read = next - position;
    let sign_extend = value & 1 != 0;
    let mut signed = (value >> 1) as i32;
    if sign_extend {
        signed |= match bytes_read {
            1 => 0xffff_ffc0u32 as i32,
            2 => 0xffff_e000u32 as i32,
            _ => 0xf000_0000u32 as i32,
        };
    }
    Ok((signed, next))
}

fn read_blob(heap: &[u8], index: u32) -> Result<&[u8], String> {
    if index == 0 {
        return Ok(&[]);
    }
    let position = usize::try_from(index).map_err(|_| "blob index overflow")?;
    let (length, start) = read_compressed_uint(heap, position)?;
    let end = start
        .checked_add(length as usize)
        .ok_or("blob range overflow")?;
    heap.get(start..end).ok_or_else(|| "blob is out of bounds".to_string())
}

fn decode_document_path(blob_heap: &[u8], document_blob_index: u32) -> Result<String, String> {
    let raw = read_blob(blob_heap, document_blob_index)?;
    let Some(&separator_byte) = raw.first() else {
        return Err("empty document name blob".to_string());
    };
    let separator = if separator_byte == 0 {
        '/'
    } else if separator_byte.is_ascii_graphic() {
        separator_byte as char
    } else {
        return Err("invalid document separator".to_string());
    };
    let mut position = 1usize;
    let mut parts = Vec::new();
    while position < raw.len() {
        let (part_index, next) = read_compressed_uint(raw, position)?;
        position = next;
        let part = read_blob(blob_heap, part_index)?;
        parts.push(String::from_utf8_lossy(part).into_owned());
    }
    if parts.is_empty() {
        return Err("document name has no parts".to_string());
    }
    Ok(parts.join(&separator.to_string()))
}

#[derive(Debug, Clone, Copy)]
struct VisiblePoint {
    document: u32,
    line: u32,
    column: u32,
}

fn parse_sequence_points(blob: &[u8], initial_document: u32) -> Result<Vec<VisiblePoint>, String> {
    if blob.is_empty() {
        return Ok(Vec::new());
    }
    let mut position = 0usize;
    // Header: local signature token (ignored for source location).
    let (_, next) = read_compressed_uint(blob, position)?;
    position = next;
    let mut document = initial_document;
    if document == 0 {
        let (document_row, next) = read_compressed_uint(blob, position)?;
        position = next;
        if document_row == 0 {
            return Err("sequence point document row is nil".to_string());
        }
        document = document_row;
    }
    let (mut il_offset, next) = read_compressed_uint(blob, position)?;
    position = next;
    let mut previous_line: Option<i32> = None;
    let mut previous_column = 0i32;
    let mut first = true;
    let mut visible = Vec::new();
    loop {
        if !first {
            let (mut delta_offset, next) = read_compressed_uint(blob, position)?;
            position = next;
            while delta_offset == 0 {
                let (document_row, after_document) = read_compressed_uint(blob, position)?;
                position = after_document;
                if document_row == 0 {
                    return Err("sequence point document row is nil".to_string());
                }
                document = document_row;
                let (next_delta, after_delta) = read_compressed_uint(blob, position)?;
                position = after_delta;
                delta_offset = next_delta;
            }
            il_offset = il_offset
                .checked_add(delta_offset)
                .ok_or("sequence point IL offset overflow")?;
        }
        first = false;
        let (delta_lines, next) = read_compressed_uint(blob, position)?;
        position = next;
        let delta_columns = if delta_lines == 0 {
            let (columns, next) = read_compressed_uint(blob, position)?;
            position = next;
            columns as i32
        } else {
            let (columns, next) = read_compressed_signed_int(blob, position)?;
            position = next;
            columns
        };
        if delta_lines == 0 && delta_columns == 0 {
            // Hidden sequence point: no line/column fields follow.
        } else {
            let (start_line, start_column) = if let Some(previous_line) = previous_line {
                let (delta_line, next) = read_compressed_signed_int(blob, position)?;
                position = next;
                let line = previous_line
                    .checked_add(delta_line)
                    .ok_or("sequence point line overflow")?;
                let (delta_column, next) = read_compressed_signed_int(blob, position)?;
                position = next;
                let column = previous_column
                    .checked_add(delta_column)
                    .ok_or("sequence point column overflow")?;
                if line < 0 || column < 0 {
                    return Err("sequence point line/column out of range".to_string());
                }
                (line, column)
            } else {
                let (line, next) = read_compressed_uint(blob, position)?;
                position = next;
                let (column, next) = read_compressed_uint(blob, position)?;
                position = next;
                (line as i32, column as i32)
            };
            previous_line = Some(start_line);
            previous_column = start_column;
            let line = u32::try_from(start_line).map_err(|_| "invalid sequence point line")?;
            let column =
                u32::try_from(start_column).map_err(|_| "invalid sequence point column")?;
            visible.push(VisiblePoint {
                document,
                line,
                column,
            });
        }
        if position >= blob.len() {
            break;
        }
    }
    Ok(visible)
}

fn row_size_for_table(
    table: usize,
    header: &TableHeader,
    pe: &PeInfo,
) -> Result<usize, String> {
    let heap_sizes = header.heap_sizes;
    let string_index = if heap_sizes & 0x01 != 0 { 4 } else { 2 };
    let guid_index = if heap_sizes & 0x02 != 0 { 4 } else { 2 };
    let blob_index = if heap_sizes & 0x04 != 0 { 4 } else { 2 };
    let document_index = metadata_index_size(&header.rows, 48);
    let local_variable_index = metadata_index_size(&header.rows, 51);
    let local_constant_index = metadata_index_size(&header.rows, 52);
    let import_scope_index = metadata_index_size(&header.rows, 53);
    let method_index = metadata_index_size(&pe.rows, 6);
    let size = match table {
        48 => blob_index * 2 + guid_index * 2,
        49 => document_index + blob_index,
        50 => {
            method_index + import_scope_index + local_variable_index + local_constant_index + 8
        }
        51 => 4 + string_index,
        52 => string_index + blob_index,
        53 => import_scope_index + blob_index,
        54 => method_index * 2,
        _ => return Err(format!("unexpected Portable PDB table {table}")),
    };
    Ok(size)
}


struct ResolvedPdbLocation {
    file_path: String,
    line: u32,
    column: u32,
    is_async_state_machine: bool,
}

fn resolve_from_portable_pdb(
    pdb_bytes: &[u8],
    pe: &PeInfo,
    expected_guid: &[u8; 16],
    method_token: u32,
) -> Result<ResolvedPdbLocation, SourceLookupError> {
    let streams = parse_metadata_streams(pdb_bytes).map_err(|message| {
        error(
            CpuFrameSourceUnavailableReason::PdbUnavailable,
            format!("Portable PDB is invalid: {message}"),
        )
    })?;
    let pdb_stream = streams.get("#Pdb").ok_or_else(|| {
        error(
            CpuFrameSourceUnavailableReason::PdbUnavailable,
            "File is not a Portable PDB (missing #Pdb stream).",
        )
    })?;
    if pdb_stream.len() < 20 {
        return Err(error(
            CpuFrameSourceUnavailableReason::PdbUnavailable,
            "Portable PDB identity is truncated.",
        ));
    }
    if &pdb_stream[..16] != expected_guid {
        return Err(error(
            CpuFrameSourceUnavailableReason::PdbMismatch,
            "Portable PDB identity does not match the module's recorded managed PDB identity.",
        ));
    }
    let table_stream = streams
        .get("#~")
        .or_else(|| streams.get("#-"))
        .ok_or_else(|| {
            error(
                CpuFrameSourceUnavailableReason::PdbUnavailable,
                "Portable PDB has no metadata table stream.",
            )
        })?;
    let header = parse_table_header(table_stream).map_err(|message| {
        error(
            CpuFrameSourceUnavailableReason::PdbUnavailable,
            format!("Portable PDB table header is invalid: {message}"),
        )
    })?;
    let blob_heap = streams.get("#Blob").ok_or_else(|| {
        error(
            CpuFrameSourceUnavailableReason::PdbUnavailable,
            "Portable PDB has no #Blob heap.",
        )
    })?;
    let blob_index = if header.heap_sizes & 0x04 != 0 { 4 } else { 2 };

    let mut doc_offset: Option<(usize, usize)> = None;
    let mut mdi_offset: Option<(usize, usize)> = None;
    let mut state_machine_offset: Option<(usize, usize)> = None;
    let mut position = header.data_start;
    for table in 0..=54usize {
        let count = header.rows[table] as usize;
        if count == 0 {
            continue;
        }
        if table < 48 {
            return Err(error(
                CpuFrameSourceUnavailableReason::PdbUnavailable,
                format!("Portable PDB has unsupported TypeSystem table {table}."),
            ));
        }
        let row_size = row_size_for_table(table, &header, pe).map_err(|message| {
            error(
                CpuFrameSourceUnavailableReason::PdbUnavailable,
                format!("Portable PDB table layout is unsupported: {message}"),
            )
        })?;
        let table_size = count.checked_mul(row_size).ok_or_else(|| {
            error(
                CpuFrameSourceUnavailableReason::PdbUnavailable,
                "Portable PDB table size overflow.",
            )
        })?;
        let end = position.checked_add(table_size).ok_or_else(|| {
            error(
                CpuFrameSourceUnavailableReason::PdbUnavailable,
                "Portable PDB table range overflow.",
            )
        })?;
        if end > table_stream.len() {
            return Err(error(
                CpuFrameSourceUnavailableReason::PdbUnavailable,
                "Portable PDB table is truncated.",
            ));
        }
        match table {
            48 => doc_offset = Some((position, row_size)),
            49 => mdi_offset = Some((position, row_size)),
            54 => state_machine_offset = Some((position, row_size)),
            _ => {}
        }
        position = end;
    }
    let (doc_offset, doc_row_size) = doc_offset.ok_or_else(|| {
        error(
            CpuFrameSourceUnavailableReason::PdbUnavailable,
            "Portable PDB has no Document table.",
        )
    })?;
    let (mdi_offset, mdi_row_size) = mdi_offset.ok_or_else(|| {
        error(
            CpuFrameSourceUnavailableReason::PdbUnavailable,
            "Portable PDB has no MethodDebugInformation table.",
        )
    })?;
    let document_index_size = metadata_index_size(&header.rows, 48);
    let method_index_size = metadata_index_size(&pe.rows, 6);

    let rid = method_token & 0x00ff_ffff;
    if rid == 0 || rid > pe.method_def_count {
        return Err(error(
            CpuFrameSourceUnavailableReason::MethodUnavailable,
            "Method token is not present in the module PE metadata.",
        ));
    }
    let state_machine = state_machine_offset.and_then(|(offset, row_size)| {
        for row in 0..header.rows[54] as usize {
            let base = offset + row * row_size;
            let move_next = read_index(table_stream, base, method_index_size)?;
            let kickoff = read_index(table_stream, base + method_index_size, method_index_size)?;
            if move_next == rid {
                return Some(kickoff);
            }
            if kickoff == rid {
                return Some(move_next);
            }
        }
        None
    });
    let mut candidates = vec![rid];
    if let Some(mapped) = state_machine
        && mapped != 0
        && mapped != rid
    {
        candidates.push(mapped);
    }
    let mdi_rows = header.rows[49] as usize;
    let mut found_visible = None;
    for candidate in candidates {
        if candidate as usize > mdi_rows {
            continue;
        }
        let base = mdi_offset + (candidate as usize - 1) * mdi_row_size;
        let initial_document = match read_index(table_stream, base, document_index_size) {
            Some(document) => document,
            None => continue,
        };
        let sequence_blob_index =
            match read_index(table_stream, base + document_index_size, blob_index) {
                Some(index) => index,
                None => continue,
            };
        if sequence_blob_index == 0 {
            continue;
        }
        let blob = read_blob(blob_heap, sequence_blob_index).map_err(|message| {
            error(
                CpuFrameSourceUnavailableReason::PdbUnavailable,
                format!("Portable PDB sequence points are invalid: {message}"),
            )
        })?;
        let points = parse_sequence_points(blob, initial_document).map_err(|message| {
            error(
                CpuFrameSourceUnavailableReason::PdbUnavailable,
                format!("Portable PDB sequence points are invalid: {message}"),
            )
        })?;
        if points.is_empty() {
            continue;
        }
        let mut paths: Vec<(u32, String)> = Vec::new();
        for point in &points {
            if point.document == 0 || point.document as usize > header.rows[48] as usize {
                return Err(error(
                    CpuFrameSourceUnavailableReason::PdbUnavailable,
                    "Portable PDB sequence point references an invalid document.",
                ));
            }
            if !paths.iter().any(|(row, _)| *row == point.document) {
                let document_base = doc_offset + (point.document as usize - 1) * doc_row_size;
                let name_index = read_index(table_stream, document_base, blob_index).ok_or_else(
                    || {
                        error(
                            CpuFrameSourceUnavailableReason::PdbUnavailable,
                            "Portable PDB Document row is truncated.",
                        )
                    },
                )?;
                let path = decode_document_path(blob_heap, name_index).map_err(|message| {
                    error(
                        CpuFrameSourceUnavailableReason::PdbUnavailable,
                        format!("Portable PDB document name is invalid: {message}"),
                    )
                })?;
                paths.push((point.document, path));
            }
        }
        if paths.len() > 1 {
            return Err(error(
                CpuFrameSourceUnavailableReason::AmbiguousSource,
                "Method maps to multiple source documents in the Portable PDB.",
            ));
        }
        let (_, path) = paths.into_iter().next().ok_or_else(|| {
            error(
                CpuFrameSourceUnavailableReason::SourceFileUnavailable,
                "Method has no source document in the Portable PDB.",
            )
        })?;
        if !Path::new(&path).is_file() {
            return Err(error(
                CpuFrameSourceUnavailableReason::SourceFileUnavailable,
                format!("Source file is not available: {path}"),
            ));
        }
        let point = points[0];
        if point.line == 0 {
            return Err(error(
                CpuFrameSourceUnavailableReason::MethodUnavailable,
                "Method has no valid source line in the Portable PDB.",
            ));
        }
        found_visible = Some(ResolvedPdbLocation {
            file_path: path,
            line: point.line,
            column: point.column,
            is_async_state_machine: state_machine.is_some(),
        });
        break;
    }
    found_visible.ok_or_else(|| {
        error(
            CpuFrameSourceUnavailableReason::MethodUnavailable,
            "Method has no visible sequence points in the matching Portable PDB.",
        )
    })
}

fn resolve_pdb_file(
    path: &Path,
    pe: &PeInfo,
    expected_guid: &[u8; 16],
    method_token: u32,
) -> Result<ResolvedPdbLocation, SourceLookupError> {
    let bytes = fs::read(path).map_err(|read_error| {
        error(
            CpuFrameSourceUnavailableReason::PdbUnavailable,
            format!("Failed to read Portable PDB {}: {read_error}", path.display()),
        )
    })?;
    resolve_from_portable_pdb(&bytes, pe, expected_guid, method_token)
}

/// Resolves a method token from the exact module PE at the recorded IL path and
/// a matching Portable PDB. Performs file I/O; callers must invoke off the UI
/// thread.
pub(crate) fn resolve_portable_source(
    module: &ModulePdbIdentity,
    method_token: u32,
) -> Result<ResolvedSource, SourceLookupError> {
    if method_token & 0xff00_0000 != 0x0600_0000 || method_token & 0x00ff_ffff == 0 {
        return Err(error(
            CpuFrameSourceUnavailableReason::MethodUnavailable,
            "Method token is not a valid MethodDef token.",
        ));
    }
    if module.managed_pdb_signature == [0u8; 16] {
        return Err(error(
            CpuFrameSourceUnavailableReason::PdbUnavailable,
            "ModuleLoad did not record a managed PDB identity for this module.",
        ));
    }
    let il_path = Path::new(&module.il_path);
    let dll_stamp = FileStamp::read(il_path).ok_or_else(|| {
        error(
            CpuFrameSourceUnavailableReason::ModuleUnavailable,
            format!("Module file is not available: {}", il_path.display()),
        )
    })?;
    let dll_bytes = fs::read(il_path).map_err(|read_error| {
        error(
            CpuFrameSourceUnavailableReason::ModuleUnavailable,
            format!("Failed to read module {}: {read_error}", il_path.display()),
        )
    })?;
    let pe = parse_pe(&dll_bytes).map_err(|message| {
        error(
            CpuFrameSourceUnavailableReason::ModuleUnavailable,
            format!("Module PE at {} is invalid: {message}", il_path.display()),
        )
    })?;
    if method_token & 0x00ff_ffff > pe.method_def_count {
        return Err(error(
            CpuFrameSourceUnavailableReason::MethodUnavailable,
            "Method token is not present in the module PE metadata.",
        ));
    }
    let Some(codeview) = pe.codeview.as_ref() else {
        return Err(error(
            CpuFrameSourceUnavailableReason::ModuleIdentityMismatch,
            "Module PE has no CodeView managed PDB identity.",
        ));
    };
    if codeview.guid != module.managed_pdb_signature
        || codeview.age != module.managed_pdb_age
    {
        return Err(error(
            CpuFrameSourceUnavailableReason::ModuleIdentityMismatch,
            "Module PE debug identity does not match the managed PDB identity recorded by ModuleLoad.",
        ));
    }
    let sidecar = il_path.with_extension("pdb");
    let mut candidates = Vec::new();
    if sidecar.is_file() {
        candidates.push(sidecar.clone());
    } else {
        if let Some(build_path) = module.managed_pdb_build_path.as_deref()
            && !build_path.trim().is_empty()
        {
            let candidate = PathBuf::from(build_path);
            if candidate.is_file() {
                candidates.push(candidate);
            }
        }
        if let Some(path) = codeview.path.as_deref() {
            let candidate = PathBuf::from(path);
            if candidate.is_file() && !candidates.contains(&candidate) {
                candidates.push(candidate);
            }
        }
    }
    let Some(pdb_path) = candidates.into_iter().next() else {
        if pe.embedded_portable_pdb {
            return Err(error(
                CpuFrameSourceUnavailableReason::PdbUnavailable,
                "Module uses an embedded Portable PDB, which is not supported for source navigation.",
            ));
        }
        return Err(error(
            CpuFrameSourceUnavailableReason::PdbUnavailable,
            "No Portable PDB was found next to the module or at its recorded build path.",
        ));
    };
    let pdb_stamp = FileStamp::read(&pdb_path).ok_or_else(|| {
        error(
            CpuFrameSourceUnavailableReason::PdbUnavailable,
            format!("Portable PDB is not readable: {}", pdb_path.display()),
        )
    })?;
    let resolved = resolve_pdb_file(&pdb_path, &pe, &codeview.guid, method_token)?;
    Ok(ResolvedSource {
        location: CpuFrameSourceLocation {
            file_path: resolved.file_path,
            line: resolved.line,
            column: (resolved.column > 0).then_some(resolved.column),
            module_mvid: hex_bytes(&pe.module_mvid),
            is_async_state_machine: resolved.is_async_state_machine,
        },
        pdb_path,
        dll_stamp,
        pdb_stamp,
    })
}


#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn compressed_signed_integers_sign_extend_by_width() {
        assert_eq!(read_compressed_signed_int(&[0x7e], 0).unwrap(), (63, 1));
        assert_eq!(read_compressed_signed_int(&[0x7f], 0).unwrap(), (-1, 1));
        assert_eq!(read_compressed_signed_int(&[0x01], 0).unwrap(), (-64, 1));
        let two_byte = [0x80, 0x01];
        assert_eq!(read_compressed_signed_int(&two_byte, 0).unwrap(), (-8192, 2));
        assert!(read_compressed_uint(&[0xff], 0).is_err());
    }

    #[test]
    fn invalid_module_and_missing_files_return_explicit_reasons() {
        let module = ModulePdbIdentity {
            il_path: "/tmp/mink-833-missing-module.dll".to_string(),
            managed_pdb_signature: [1u8; 16],
            managed_pdb_age: 1,
            managed_pdb_build_path: None,
        };
        let missing = resolve_portable_source(&module, 0x0600_0001).unwrap_err();
        assert_eq!(
            missing.reason,
            CpuFrameSourceUnavailableReason::ModuleUnavailable
        );
        let fake = ModulePdbIdentity {
            il_path: "/tmp/mink-833-not-a-real-file.dll".to_string(),
            managed_pdb_signature: [0u8; 16],
            managed_pdb_age: 0,
            managed_pdb_build_path: None,
        };
        let no_pdb = resolve_portable_source(&fake, 0x0600_0001).unwrap_err();
        assert_eq!(no_pdb.reason, CpuFrameSourceUnavailableReason::PdbUnavailable);
        assert!(parse_pe(b"not a pe").is_err());
        assert!(parse_metadata_streams(b"BSJB").is_err());
    }
}
