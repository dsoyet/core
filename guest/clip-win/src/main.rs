#![windows_subsystem = "windows"]

mod clipboard;
mod protocol;
mod session;

use protocol::*;
use session::active;
use std::{
    io,
    ptr::{null, null_mut},
};
use windows_sys::{
    Win32::{Foundation::*, System::DataExchange::*, UI::WindowsAndMessaging::*},
    core::w,
};

struct Agent {
    window: HWND,
    port: Port,
    online: bool,
    ready: bool,
    local: bool,
    requested: bool,
    seen: u32,
}

impl Agent {
    fn reset(&mut self) {
        self.ready = false;
        self.local = false;
        self.requested = false;
    }

    fn caps(&self, request: u32) -> io::Result<()> {
        self.port
            .send(CAPS, &[request.to_le_bytes(), FLAGS.to_le_bytes()].concat())
    }

    fn poll(&mut self) -> io::Result<()> {
        unsafe {
            let mut msg = MSG::default();
            while PeekMessageW(&mut msg, null_mut(), 0, 0, PM_REMOVE) != 0 {
                if msg.message == WM_QUIT {
                    return Err(io::ErrorKind::BrokenPipe.into());
                }
                DispatchMessageW(&msg);
            }
            if IsWindow(self.window) == 0 {
                return Err(io::ErrorKind::BrokenPipe.into());
            }
        }
        if !active() {
            self.online = false;
            self.reset();
        } else if !self.online {
            self.online = true;
            self.seen = clipboard::sequence();
            self.caps(1)?;
        } else if self.ready {
            let current = clipboard::sequence();
            if current != self.seen {
                self.seen = current;
                self.requested = false;
                self.local =
                    clipboard::available() && unsafe { GetClipboardOwner() != self.window };
                if self.local {
                    self.port.send(GRAB, &TEXT)?;
                } else {
                    self.port.send(RELEASE, &TEXT[..4])?;
                }
            }
        }
        Ok(())
    }

    fn message(&mut self, kind: u32, data: &[u8]) -> io::Result<()> {
        if !active() {
            self.online = false;
            self.reset();
            return Ok(());
        }
        if kind == CAPS && data.len() >= 8 {
            self.reset();
            self.ready = word(&data[4..]) & FLAGS == FLAGS;
            if self.ready && word(data) != 0 {
                self.caps(0)?;
            }
            return Ok(());
        }
        if !self.ready || !data.starts_with(&TEXT[..4]) {
            return Ok(());
        }
        match kind {
            GRAB => {
                self.local = false;
                self.requested = data[4..].as_chunks::<4>().0.contains(&1u32.to_le_bytes());
                if self.requested {
                    self.port.send(REQUEST, &TEXT)?;
                }
            }
            REQUEST if data == TEXT && self.local => {
                if let Some(text) = clipboard::read(self.window, self.seen) {
                    self.port
                        .send(DATA, &[&TEXT[..], text.as_bytes()].concat())?;
                } else {
                    self.port.send(RELEASE, &TEXT[..4])?;
                }
            }
            DATA if data.starts_with(&TEXT) && self.requested => {
                self.requested = false;
                if let Some(seq) = clipboard::write(self.window, self.seen, &data[8..]) {
                    self.seen = seq;
                }
            }
            RELEASE if !self.local => {
                self.requested = false;
                if let Some(seq) = clipboard::write(self.window, self.seen, &[]) {
                    self.seen = seq;
                }
            }
            _ => {}
        }
        Ok(())
    }

    fn run(&mut self) -> io::Result<()> {
        let mut decoder = Decoder::default();
        let mut buffer = [0u8; 8192];
        loop {
            self.poll()?;
            let n = self.port.read(&mut buffer, || self.poll())?;
            decoder.receive(&buffer[..n], |kind, data| self.message(kind, data))?;
        }
    }
}

fn run() -> io::Result<()> {
    let Some(port) = session::start()? else {
        return Ok(());
    };
    unsafe {
        let window = CreateWindowExW(
            0,
            w!("STATIC"),
            w!("clip-win"),
            WS_POPUP,
            0,
            0,
            0,
            0,
            null_mut(),
            null_mut(),
            null_mut(),
            null(),
        );
        if window.is_null() {
            return Err(io::Error::last_os_error());
        }
        session::check(AddClipboardFormatListener(window))?;
        let mut agent = Agent {
            window,
            port: Port(port),
            online: true,
            ready: false,
            local: false,
            requested: false,
            seen: clipboard::sequence(),
        };

        let result = loop {
            match agent.run() {
                // vioser returns STATUS_INSUFFICIENT_RESOURCES while the host is disconnected.
                Err(err)
                    if err.raw_os_error() == Some(ERROR_NO_SYSTEM_RESOURCES as i32)
                        || matches!(
                            err.kind(),
                            io::ErrorKind::UnexpectedEof | io::ErrorKind::Interrupted
                        ) =>
                {
                    agent.reset();
                    agent.online = false;
                    std::thread::sleep(std::time::Duration::from_millis(500));
                }
                other => break other,
            }
        };
        RemoveClipboardFormatListener(window);
        DestroyWindow(window);
        CloseHandle(port);
        result
    }
}

fn main() {
    if let Err(error) = run() {
        std::process::exit(error.raw_os_error().unwrap_or(1));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn stream_and_text() {
        let text = "中文🏔️\r\nline\n".repeat(400);
        let body = [&TEXT[..], text.as_bytes()].concat();
        let msg: Vec<u8> = [1, DATA, 0, 0, body.len() as u32]
            .into_iter()
            .flat_map(u32::to_le_bytes)
            .chain(body.iter().copied())
            .collect();
        let mut stream = Vec::new();
        for part in msg.chunks(1024) {
            stream.extend_from_slice(&1u32.to_le_bytes());
            stream.extend_from_slice(&(part.len() as u32).to_le_bytes());
            stream.extend_from_slice(part);
        }
        let mut decoder = Decoder::default();
        let mut count = 0;
        for part in stream.chunks(91) {
            decoder
                .receive(part, |kind, body| {
                    count += 1;
                    assert_eq!(kind, DATA);
                    let words = clipboard::wide(&body[8..]).unwrap();
                    assert_eq!(
                        String::from_utf16(&words).unwrap(),
                        "中文🏔️\r\nline\r\n".repeat(400) + "\0"
                    );
                    Ok(())
                })
                .unwrap();
        }
        assert_eq!(count, 1);
        assert!(
            decoder
                .receive(&[1, 0, 0, 0, 0xff, 0xff, 0xff, 0xff], |_, _| Ok(()))
                .is_err()
        );
        assert!(clipboard::wide(b"a\0b").is_none());
        assert!(clipboard::wide(b"\xff").is_none());
    }
}
