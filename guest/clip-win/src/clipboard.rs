use crate::{protocol::MAX, session::active};
use windows_sys::Win32::{
    Foundation::*,
    System::{DataExchange::*, Memory::*, Ole::CF_UNICODETEXT, Threading::Sleep},
};
const FORMAT: u32 = CF_UNICODETEXT as u32;

pub fn sequence() -> u32 {
    unsafe { GetClipboardSequenceNumber() }
}

pub fn available() -> bool {
    unsafe { IsClipboardFormatAvailable(FORMAT) != 0 }
}

fn open<T>(window: HWND, expected: u32, op: impl FnOnce() -> Option<T>) -> Option<T> {
    for _ in 0..8 {
        if !active() || sequence() != expected {
            break;
        }
        unsafe {
            if OpenClipboard(window) != 0 {
                let value = if active() && sequence() == expected {
                    op()
                } else {
                    None
                };
                CloseClipboard();
                return value;
            }
            Sleep(10);
        }
    }
    None
}

pub fn read(window: HWND, expected: u32) -> Option<String> {
    open(window, expected, || unsafe {
        let handle = GetClipboardData(FORMAT);
        if handle.is_null() {
            return None;
        }
        let n = GlobalSize(handle) / 2;
        if n == 0 || n > MAX * 2 + 32 {
            return None;
        }
        let p = GlobalLock(handle).cast::<u16>();
        if p.is_null() {
            return None;
        }
        let data = std::slice::from_raw_parts(p, n);
        let text = data
            .iter()
            .position(|&w| w == 0)
            .and_then(|end| String::from_utf16(&data[..end]).ok());
        GlobalUnlock(handle);
        text.map(|s| s.replace("\r\n", "\n"))
            .filter(|s| s.len() <= MAX && !s.is_empty())
    })
}

pub fn wide(bytes: &[u8]) -> Option<Vec<u16>> {
    let text = std::str::from_utf8(bytes.strip_suffix(&[0]).unwrap_or(bytes)).ok()?;
    if text.contains('\0') {
        return None;
    }
    Some(
        text.replace("\r\n", "\n")
            .replace('\n', "\r\n")
            .encode_utf16()
            .chain([0])
            .collect(),
    )
}

pub fn write(window: HWND, expected: u32, bytes: &[u8]) -> Option<u32> {
    let words = wide(bytes)?;
    open(window, expected, || unsafe {
        if words.len() == 1 {
            return (GetClipboardOwner() == window && EmptyClipboard() != 0).then(sequence);
        }
        let handle = GlobalAlloc(GMEM_MOVEABLE, words.len() * 2);
        if handle.is_null() {
            return None;
        }
        let p = GlobalLock(handle).cast::<u16>();
        if !p.is_null() {
            p.copy_from_nonoverlapping(words.as_ptr(), words.len());
            GlobalUnlock(handle);
            if active() && EmptyClipboard() != 0 && !SetClipboardData(FORMAT, handle).is_null() {
                return Some(sequence());
            }
        }
        GlobalFree(handle);
        None
    })
}
