use super::*;
use serde::{de::DeserializeOwned, Serialize};
use sha2::{Digest, Sha256};
use std::{
    fs,
    path::PathBuf,
    ptr::{null, null_mut},
};
use windows_sys::Win32::{
    Foundation::LocalFree, Security::Cryptography::*, Storage::FileSystem::*,
};

fn path(scope: &str) -> Result<PathBuf> {
    let root = std::env::var_os("LOCALAPPDATA").ok_or("无法定位本地设置")?;
    Ok(PathBuf::from(root)
        .join("wooc")
        .join(format!("{:x}.dat", Sha256::digest(scope.as_bytes()))))
}
fn crypt(mut bytes: Vec<u8>, decrypt: bool) -> Result<Vec<u8>> {
    if bytes.is_empty() || bytes.len() > 1_048_576 {
        return Err("本地数据无效");
    }
    unsafe {
        let input = CRYPT_INTEGER_BLOB {
            cbData: bytes.len() as u32,
            pbData: bytes.as_mut_ptr(),
        };
        let mut out = std::mem::zeroed::<CRYPT_INTEGER_BLOB>();
        let ok = if decrypt {
            CryptUnprotectData(
                &input,
                null_mut(),
                null(),
                null(),
                null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut out,
            )
        } else {
            CryptProtectData(
                &input,
                null(),
                null(),
                null(),
                null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut out,
            )
        };
        if ok == 0 || out.pbData.is_null() {
            return Err("无法访问本机加密数据");
        }
        let result = std::slice::from_raw_parts(out.pbData, out.cbData as usize).to_vec();
        LocalFree(out.pbData.cast());
        Ok(result)
    }
}
fn read<T: DeserializeOwned>(scope: &str) -> Result<Option<T>> {
    let bytes = match fs::read(path(scope)?) {
        Ok(b) => b,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        _ => return Err("读取本机设置失败"),
    };
    serde_json::from_slice(&crypt(bytes, true)?)
        .map(Some)
        .map_err(|_| "本机数据格式无效")
}
pub fn save(scope: &str, data: &impl Serialize) -> Result<()> {
    let dest = path(scope)?;
    let tmp = dest.with_extension(format!("{}.tmp", std::process::id()));
    let bytes = crypt(serde_json::to_vec(data).map_err(|_| "设置格式错误")?, false)?;
    let err = "保存设置失败";
    fs::create_dir_all(dest.parent().ok_or(err)?).map_err(|_| err)?;
    fs::write(&tmp, bytes).map_err(|_| err)?;
    use std::os::windows::ffi::OsStrExt;
    let w = |p: &PathBuf| p.as_os_str().encode_wide().chain([0]).collect::<Vec<_>>();
    if unsafe {
        MoveFileExW(
            w(&tmp).as_ptr(),
            w(&dest).as_ptr(),
            MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH,
        )
    } == 0
    {
        let _ = fs::remove_file(tmp);
        return Err(err);
    }
    Ok(())
}
pub fn config() -> Config {
    read::<Config>("settings")
        .ok()
        .flatten()
        .filter(|c| c.start().is_ok())
        .unwrap_or_default()
}
pub fn memory() -> MemoryBook {
    read::<MemoryBook>("memory")
        .ok()
        .flatten()
        .map(|m| m.normalized())
        .unwrap_or_default()
}
pub fn save_memory(book: &MemoryBook) -> Result<()> {
    save("memory", &book.normalized())
}
pub fn key() -> Result<String> {
    read::<String>("openai-live-key")?
        .filter(|s| valid_key(s))
        .ok_or("请填写 OpenAI API Key")
}
fn valid_key(s: &str) -> bool {
    s.starts_with("sk-")
        && (19..=515).contains(&s.len())
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-_".contains(&b))
}
pub fn set_key(s: &str) -> Result<()> {
    if !valid_key(s) {
        return Err("密钥格式无效");
    }
    save("openai-live-key", &s)
}
pub fn delete() -> Result<()> {
    fs::remove_file(path("openai-live-key")?).map_err(|_| "删除密钥失败")
}
#[test]
fn legacy_config() {
    let c: Config =
        serde_json::from_str(r#"{"Model":"gpt-live-1.2","Editor":"gpt-6-luna"}"#).unwrap();
    assert!(c.start().is_ok());
    assert!(c.play_replies);
    let muted = Config {
        play_replies: false,
        ..c
    };
    let saved = serde_json::to_vec(&muted).unwrap();
    let loaded: Config = serde_json::from_slice(&saved).unwrap();
    assert!(!loaded.play_replies);
    assert!(loaded.start().unwrap()["session"]["instructions"]
        .as_str()
        .unwrap()
        .contains("保持静默"));
    let bytes = b"local fixture".to_vec();
    assert_eq!(
        crypt(crypt(bytes.clone(), false).unwrap(), true).unwrap(),
        bytes
    );
}
