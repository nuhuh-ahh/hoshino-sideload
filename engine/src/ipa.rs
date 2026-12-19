use std::fs::File;
use std::io::Read;
use std::path::Path;

use base64::prelude::*;
use serde::Serialize;

#[derive(Serialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct IpaMeta {
    pub bundle_id: String,
    pub name: String,
    pub version: String,
    pub build: String,
    pub min_os: Option<String>,
    pub size_bytes: u64,
    pub icon_base64: Option<String>,
}

/// Read metadata straight out of the IPA zip without extracting the whole archive.
pub fn inspect_ipa(path: &Path) -> Result<IpaMeta, String> {
    let file = File::open(path).map_err(|e| format!("Không mở được file IPA: {e}"))?;
    let size_bytes = file.metadata().map(|m| m.len()).unwrap_or(0);
    let mut zip = zip::ZipArchive::new(file)
        .map_err(|e| format!("File không phải IPA hợp lệ (không đọc được zip): {e}"))?;

    let mut info: Option<plist::Dictionary> = None;
    let mut prefix = String::new();

    for i in 0..zip.len() {
        let mut entry = zip.by_index(i).map_err(|e| format!("Lỗi đọc zip: {e}"))?;
        let name = entry
            .name()
            .map_err(|e| format!("Lỗi đọc tên entry trong zip: {e}"))?
            .to_string();
        if let Some(rest) = name.strip_prefix("Payload/") {
            let parts: Vec<&str> = rest.split('/').collect();
            if parts.len() == 2 && parts[0].ends_with(".app") && parts[1] == "Info.plist" {
                let mut buf = Vec::new();
                entry
                    .read_to_end(&mut buf)
                    .map_err(|e| format!("Lỗi đọc Info.plist: {e}"))?;
                let dict: plist::Dictionary = plist::from_bytes(&buf)
                    .map_err(|e| format!("Info.plist trong IPA không hợp lệ: {e}"))?;
                info = Some(dict);
                prefix = format!("Payload/{}/", parts[0]);
                break;
            }
        }
    }

    let info = info.ok_or_else(|| {
        "File không phải IPA hợp lệ: thiếu Payload/*.app/Info.plist".to_string()
    })?;

    let get = |k: &str| {
        info.get(k)
            .and_then(|v| v.as_string())
            .map(|s| s.to_string())
    };

    let bundle_id = get("CFBundleIdentifier")
        .ok_or_else(|| "IPA thiếu CFBundleIdentifier trong Info.plist".to_string())?;
    let name = get("CFBundleDisplayName")
        .or_else(|| get("CFBundleName"))
        .unwrap_or_else(|| "Unknown".to_string());
    let version = get("CFBundleShortVersionString").unwrap_or_else(|| "0.0".to_string());
    let build = get("CFBundleVersion").unwrap_or_else(|| version.clone());
    let min_os = get("MinimumOSVersion");

    // Pick the largest loose AppIcon*.png inside the .app bundle (if any).
    let mut best: Option<(u64, usize)> = None;
    for i in 0..zip.len() {
        if let Ok(entry) = zip.by_index(i) {
            let Ok(name) = entry.name() else { continue };
            if let Some(rest) = name.strip_prefix(&prefix) {
                if !rest.contains('/') && rest.starts_with("AppIcon") && rest.ends_with(".png") {
                    let size = entry.size();
                    if best.map(|(b, _)| size > b).unwrap_or(true) {
                        best = Some((size, i));
                    }
                }
            }
        }
    }

    let icon_base64 = best.and_then(|(size, idx)| {
        if size == 0 || size > 400_000 {
            return None;
        }
        let mut entry = zip.by_index(idx).ok()?;
        let mut buf = Vec::with_capacity(size as usize);
        entry.read_to_end(&mut buf).ok()?;
        Some(BASE64_STANDARD.encode(&buf))
    });

    Ok(IpaMeta {
        bundle_id,
        name,
        version,
        build,
        min_os,
        size_bytes,
        icon_base64,
    })
}
