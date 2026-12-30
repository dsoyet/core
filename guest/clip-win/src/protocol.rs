use crate::session::active;
use std::io;
use windows_sys::Win32::{
    Foundation::*,
    Storage::FileSystem::*,
    System::{IO::*, Threading::*},
};

pub const CAPS: u32 = 6;
pub const FLAGS: u32 = (1 << 5) | (1 << 6);
pub const GRAB: u32 = 7;
pub const REQUEST: u32 = 8;
pub const RELEASE: u32 = 9;
pub const DATA: u32 = 4;
pub const TEXT: [u8; 8] = [0, 0, 0, 0, 1, 0, 0, 0];
pub const MAX: usize = 1024 * 1024 - 28;
const CHUNK: usize = 2048;

pub fn word(b: &[u8]) -> u32 {
    u32::from_le_bytes(b[..4].try_into().unwrap())
}

fn encode(kind: u32, payload: &[u8]) -> Vec<u8> {
    let mut msg: Vec<u8> = [1, kind, 0, 0, payload.len() as u32]
        .into_iter()
        .flat_map(u32::to_le_bytes)
        .collect();
    msg.extend_from_slice(payload);
    msg
}

#[derive(Default)]
pub struct Decoder {
    stream: Vec<u8>,
    message: Vec<u8>,
}

impl Decoder {
    pub fn receive(
        &mut self,
        bytes: &[u8],
        mut on_message: impl FnMut(u32, &[u8]) -> io::Result<()>,
    ) -> io::Result<()> {
        self.stream.extend_from_slice(bytes);
        let mut data = &self.stream[..];
        while data.len() >= 8 {
            let n = word(&data[4..]) as usize;
            if word(data) != 1 || !(1..=CHUNK).contains(&n) {
                return Err(io::ErrorKind::InvalidData.into());
            }
            if data.len() < n + 8 {
                break;
            }
            self.message.extend_from_slice(&data[8..8 + n]);
            data = &data[8 + n..];
            let msg = &self.message;
            if msg.len() < 20 {
                continue;
            }
            let size = word(&msg[16..]) as usize;
            if word(msg) != 1 || size > MAX + 8 || msg.len() > size + 20 {
                return Err(io::ErrorKind::InvalidData.into());
            }
            if msg.len() == size + 20 {
                on_message(word(&msg[4..]), &msg[20..])?;
                self.message.clear();
            }
        }
        self.stream.drain(..self.stream.len() - data.len());
        Ok(())
    }
}

#[derive(Clone, Copy)]
pub struct Port(pub HANDLE);

impl Port {
    // A pending read can overlap the reply triggered by a local copy.
    // Each operation owns a distinct event and drains cancellation before return.
    fn transfer(
        &self,
        start: impl FnOnce(*mut u32, *mut OVERLAPPED) -> i32,
        wait_ms: u32,
        mut idle: impl FnMut() -> io::Result<()>,
    ) -> io::Result<usize> {
        use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
        unsafe {
            let event = CreateEventW(std::ptr::null(), 1, 0, std::ptr::null());
            if event.is_null() {
                return Err(io::Error::last_os_error());
            }
            let event = OwnedHandle::from_raw_handle(event);
            let mut ol = OVERLAPPED {
                hEvent: event.as_raw_handle(),
                ..Default::default()
            };
            let mut n = 0;
            if start(&mut n, &mut ol) == 0 {
                if GetLastError() != ERROR_IO_PENDING {
                    return Err(io::Error::last_os_error());
                }
                while GetOverlappedResultEx(self.0, &ol, &mut n, wait_ms, 0) == 0 {
                    if GetLastError() != WAIT_TIMEOUT {
                        return Err(io::Error::last_os_error());
                    }
                    if let Err(err) = idle() {
                        CancelIoEx(self.0, &ol);
                        GetOverlappedResult(self.0, &ol, &mut n, 1);
                        return Err(err);
                    }
                }
            }
            if n == 0 {
                return Err(io::ErrorKind::UnexpectedEof.into());
            }
            Ok(n as usize)
        }
    }

    pub fn send(&self, kind: u32, payload: &[u8]) -> io::Result<()> {
        for chunk in encode(kind, payload).chunks(CHUNK) {
            if !active() {
                return Err(io::ErrorKind::Interrupted.into());
            }
            let mut buffer = [0u8; CHUNK + 8];
            buffer[0] = 1;
            buffer[4..8].copy_from_slice(&(chunk.len() as u32).to_le_bytes());
            buffer[8..8 + chunk.len()].copy_from_slice(chunk);
            let size = chunk.len() + 8;
            let n = self.transfer(
                |n, ol| unsafe { WriteFile(self.0, buffer.as_ptr(), size as u32, n, ol) },
                1500,
                || Err(io::ErrorKind::TimedOut.into()),
            )?;
            if n != size {
                return Err(io::ErrorKind::WriteZero.into());
            }
        }
        Ok(())
    }

    pub fn read(
        self,
        buffer: &mut [u8],
        idle: impl FnMut() -> io::Result<()>,
    ) -> io::Result<usize> {
        self.transfer(
            |n, ol| unsafe { ReadFile(self.0, buffer.as_mut_ptr(), buffer.len() as u32, n, ol) },
            40,
            idle,
        )
    }
}
