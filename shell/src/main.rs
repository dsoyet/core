mod desktop;

use desktop::Desktop;
use serde::Deserialize;
use std::{cell::Cell, rc::Rc, time::Instant};
use windows::{
    Win32::{
        Foundation::*,
        Security::*,
        System::{Console::GetConsoleWindow, Threading::*, WindowsProgramming::GetUserNameW},
        UI::{Input::KeyboardAndMouse::*, WindowsAndMessaging::*},
    },
    core::{HSTRING, PWSTR, Result, w},
};
use winit::{
    application::ApplicationHandler,
    event::{ElementState, MouseButton, WindowEvent},
    event_loop::{ActiveEventLoop, EventLoop},
    platform::windows::EventLoopBuilderExtWindows,
    window::WindowId,
};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Config {
    backend: String,
    launcher: Vec<String>,
    apps: Vec<App>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct App {
    label: String,
    path: String,
    cwd: String,
    #[serde(default)]
    args: String,
    #[serde(default)]
    env: std::collections::BTreeMap<String, String>,
    #[serde(default)]
    keys: Vec<String>,
    #[serde(default)]
    console: bool,
    #[serde(default)]
    confirm: bool,
}

fn identity() -> Result<()> {
    let mut user = [0u16; 257];
    let mut len = user.len() as u32;
    let mut token = HANDLE::default();
    let mut elevation = TOKEN_ELEVATION::default();
    let mut admin = BOOL(0);
    let integrity;
    unsafe {
        GetUserNameW(PWSTR(user.as_mut_ptr()), &mut len)?;
        OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token)?;
        let result = GetTokenInformation(
            token,
            TokenElevation,
            Some((&raw mut elevation).cast()),
            size_of_val(&elevation) as _,
            &mut len,
        );
        result?;
        let mut label = [0usize; 16];
        GetTokenInformation(
            token,
            TokenIntegrityLevel,
            Some(label.as_mut_ptr().cast()),
            size_of_val(&label) as _,
            &mut len,
        )?;
        let sid = (*label.as_ptr().cast::<TOKEN_MANDATORY_LABEL>()).Label.Sid;
        integrity = *GetSidSubAuthority(sid, 0);
        CloseHandle(token)?;
        let mut storage = [0u32; 17];
        let group = PSID(storage.as_mut_ptr().cast());
        len = size_of_val(&storage) as u32;
        CreateWellKnownSid(WinBuiltinAdministratorsSid, None, group, &mut len)?;
        CheckTokenMembership(None, group, &mut admin)?;
    }
    let user = String::from_utf16_lossy(&user)
        .trim_end_matches('\0')
        .to_owned();
    println!(
        "user={user} elevated={} admin_effective={} integrity={integrity}",
        elevation.TokenIsElevated, admin.0
    );
    assert!(
        !admin.as_bool() && integrity == 8192,
        "expected a non-admin medium integrity shell"
    );
    Ok(())
}

fn spawn(app: &App) -> Result<()> {
    let mut cmd: Vec<_> = format!("\"{}\" {}\0", app.path, app.args)
        .encode_utf16()
        .collect();
    let cwd = HSTRING::from(&app.cwd);
    // Construct a private Unicode environment only for configured applications.
    let environment = (!app.env.is_empty()).then(|| {
        use std::os::windows::ffi::OsStrExt;
        let mut vars = std::collections::BTreeMap::new();
        for (name, value) in
            std::env::vars_os().chain(app.env.iter().map(|(k, v)| (k.into(), v.into())))
        {
            vars.insert(name.to_ascii_uppercase(), value);
        }
        let mut block = Vec::new();
        for (key, value) in vars {
            block.extend(key.encode_wide());
            block.push(b'=' as u16);
            block.extend(value.encode_wide());
            block.push(0);
        }
        block.push(0);
        block
    });
    let mut process = PROCESS_INFORMATION::default();
    let startup = STARTUPINFOW {
        cb: size_of::<STARTUPINFOW>() as u32,
        ..Default::default()
    };
    // Never inherit the maintenance console's redirected handles or request elevation.
    unsafe {
        CreateProcessW(
            &HSTRING::from(&app.path),
            PWSTR(cmd.as_mut_ptr()),
            None,
            None,
            false,
            CREATE_UNICODE_ENVIRONMENT
                | if app.console {
                    CREATE_NEW_CONSOLE
                } else {
                    PROCESS_CREATION_FLAGS(0)
                },
            environment.as_ref().map(|block| block.as_ptr().cast()),
            &cwd,
            &startup,
            &mut process,
        )?;
        println!("launch={} pid={}", app.label, process.dwProcessId);
        CloseHandle(process.hThread)?;
        CloseHandle(process.hProcess)
    }
}

fn shortcut(key: &str) -> (HOT_KEY_MODIFIERS, u32) {
    let mut parts = key.split('+');
    let vk = match parts.next_back().unwrap() {
        "Enter" => VK_RETURN.0.into(),
        "Space" => VK_SPACE.0.into(),
        f if f.starts_with('F') && f.len() > 1 => {
            let n: u32 = f[1..].parse().expect("function key");
            assert!((1..=24).contains(&n));
            VK_F1.0 as u32 + n - 1
        }
        letter if letter.len() == 1 && letter.as_bytes()[0].is_ascii_alphanumeric() => {
            letter.to_ascii_uppercase().as_bytes()[0] as u32
        }
        _ => panic!("invalid key: {key}"),
    };
    let mut mods = MOD_NOREPEAT;
    for part in parts {
        mods |= match part {
            "Super" => MOD_WIN,
            "Shift" => MOD_SHIFT,
            "Ctrl" => MOD_CONTROL,
            "Alt" => MOD_ALT,
            _ => panic!("invalid modifier: {part}"),
        };
    }
    assert!(mods != MOD_NOREPEAT, "global key needs a modifier");
    (mods, vk)
}

unsafe extern "system" fn collect(hwnd: HWND, lparam: LPARAM) -> BOOL {
    // EnumWindows calls this synchronously on the caller's thread.
    unsafe {
        if IsWindowVisible(hwnd).as_bool()
            && GetWindowLongPtrW(hwnd, GWL_EXSTYLE) & WS_EX_TOOLWINDOW.0 as isize == 0
        {
            let windows = &mut *(lparam.0 as *mut Vec<(HWND, String)>);
            let mut title = [0; 96];
            let n = GetWindowTextW(hwnd, &mut title);
            if n > 0 {
                windows.push((
                    hwnd,
                    String::from_utf16_lossy(&title[..n as usize]).replace('&', "&&"),
                ));
            }
        }
    }
    TRUE
}

struct Shell {
    config: Config,
    hotkey: Rc<Cell<Option<usize>>>,
    bindings: Vec<(String, Option<usize>)>,
    desktop: Option<Desktop>,
    started: Instant,
    presented: bool,
}

impl Shell {
    fn run(&self, index: usize) {
        let app = &self.config.apps[index];
        let hwnd = self.desktop.as_ref().unwrap().hwnd;
        if app.confirm {
            let question = format!("{}?", app.label.replace('&', ""));
            if unsafe {
                MessageBoxW(
                    hwnd,
                    &HSTRING::from(question),
                    w!("Core"),
                    MB_YESNO | MB_DEFBUTTON2,
                )
            } != IDYES
            {
                return;
            }
        }
        if let Err(error) = spawn(app) {
            eprintln!("launch={} error={error}", app.label);
            unsafe {
                MessageBoxW(
                    hwnd,
                    &HSTRING::from(format!("{}\n{error}", app.path)),
                    w!("Core"),
                    MB_ICONERROR,
                );
            }
        }
    }

    fn menu(&self, event_loop: &ActiveEventLoop) -> Result<()> {
        let hwnd = self.desktop.as_ref().unwrap().hwnd;
        let previous = unsafe { GetForegroundWindow() };
        let mut windows = Vec::<(HWND, String)>::new();
        let apps = &self.config.apps;
        let chosen = unsafe {
            EnumWindows(Some(collect), LPARAM((&raw mut windows) as isize))?;
            windows.retain(|(other, _)| *other != hwnd);
            let menu = CreatePopupMenu()?;
            let result = (|| -> Result<_> {
                for (i, app) in apps.iter().enumerate() {
                    if app.confirm && i > 0 && !apps[i - 1].confirm {
                        AppendMenuW(menu, MF_SEPARATOR, 0, None)?;
                    }
                    let label = format!("{}\t{}", app.label, app.keys.join(" / "));
                    AppendMenuW(menu, MF_STRING, i + 1, &HSTRING::from(label))?;
                }
                AppendMenuW(menu, MF_STRING, apps.len() + 1, w!("E&xit to maintenance"))?;
                if !windows.is_empty() {
                    AppendMenuW(menu, MF_SEPARATOR, 0, None)?;
                }
                for (i, (_, title)) in windows.iter().enumerate() {
                    AppendMenuW(menu, MF_STRING, apps.len() + 2 + i, &HSTRING::from(title))?;
                }
                let mut rect = RECT::default();
                GetWindowRect(hwnd, &mut rect)?;
                let _ = SetForegroundWindow(hwnd);
                println!("launcher windows={}", windows.len());
                Ok(TrackPopupMenu(
                    menu,
                    TPM_RETURNCMD | TPM_NONOTIFY | TPM_CENTERALIGN | TPM_VCENTERALIGN,
                    (rect.left + rect.right) / 2,
                    (rect.top + rect.bottom) / 2,
                    0,
                    hwnd,
                    None,
                )
                .0 as usize)
            })();
            DestroyMenu(menu)?;
            result?
        };
        if chosen == 0 {
            if previous != hwnd && !previous.is_invalid() {
                unsafe {
                    let _ = SetForegroundWindow(previous);
                }
            }
        } else if chosen <= apps.len() {
            self.run(chosen - 1);
        } else if chosen == apps.len() + 1 {
            event_loop.exit();
        } else if chosen > apps.len() + 1 {
            let target = windows[chosen - apps.len() - 2].0;
            unsafe {
                if IsIconic(target).as_bool() {
                    let _ = ShowWindowAsync(target, SW_RESTORE);
                }
                let switched = SetForegroundWindow(target).as_bool();
                println!(
                    "switch target={target:?} accepted={switched} foreground={:?}",
                    GetForegroundWindow()
                );
            }
        }
        unsafe {
            SetWindowPos(
                hwnd,
                HWND_BOTTOM,
                0,
                0,
                0,
                0,
                SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE,
            )
        }
    }
}

impl ApplicationHandler for Shell {
    fn resumed(&mut self, event_loop: &ActiveEventLoop) {
        if self.desktop.is_some() {
            return;
        }
        let hint = format!(
            "Core     /     Click or press {}",
            self.config.launcher.join("  or  ")
        );
        let desktop = Desktop::new(event_loop, &self.config.backend, &hint);
        for (i, (key, _)) in self.bindings.iter().enumerate() {
            let (mods, vk) = shortcut(key);
            match unsafe { RegisterHotKey(desktop.hwnd, i as i32 + 1, mods, vk) } {
                Ok(()) => println!("registered={key}"),
                Err(error) => eprintln!("unavailable={key} error={error}"),
            }
        }
        self.desktop = Some(desktop);
    }

    fn window_event(&mut self, event_loop: &ActiveEventLoop, _: WindowId, event: WindowEvent) {
        match event {
            WindowEvent::RedrawRequested => {
                if self.desktop.as_mut().unwrap().draw() && !self.presented {
                    self.presented = true;
                    println!("first_present_us={}", self.started.elapsed().as_micros());
                }
            }
            WindowEvent::MouseInput {
                button: MouseButton::Left,
                state: ElementState::Released,
                ..
            } => self.hotkey.set(Some(0)),
            WindowEvent::CloseRequested => event_loop.exit(),
            _ => (),
        }
    }

    fn about_to_wait(&mut self, event_loop: &ActiveEventLoop) {
        let Some(id) = self.hotkey.take() else { return };
        if id > 0 {
            let Some((key, target)) = self.bindings.get(id - 1) else {
                return;
            };
            println!("hotkey={key}");
            if let Some(index) = *target {
                self.run(index);
                return;
            }
        }
        if let Err(e) = self.menu(event_loop) {
            eprintln!("launcher error={e}");
        }
    }
}

struct MaintenanceConsole(HWND);

impl Drop for MaintenanceConsole {
    fn drop(&mut self) {
        unsafe {
            let _ = ShowWindow(self.0, SW_RESTORE);
        }
    }
}

fn main() {
    let started = Instant::now();
    identity().expect("verify shell token");
    let path = std::env::current_exe()
        .unwrap()
        .with_file_name("shell.json");
    let config: Config = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    let mut bindings: Vec<_> = config.launcher.iter().map(|k| (k.clone(), None)).collect();
    for (i, app) in config.apps.iter().enumerate() {
        bindings.extend(app.keys.iter().map(|k| (k.clone(), Some(i))));
    }
    let hotkey = Rc::new(Cell::new(None));
    let mut shell = Shell {
        config,
        hotkey: hotkey.clone(),
        bindings,
        desktop: None,
        started,
        presented: false,
    };
    let mut builder = EventLoop::builder();
    builder.with_msg_hook(move |raw| {
        let msg = unsafe { &*raw.cast::<MSG>() };
        if msg.message == WM_HOTKEY {
            hotkey.set(Some(msg.wParam.0));
            return true;
        }
        false
    });
    let console = MaintenanceConsole(unsafe { GetConsoleWindow() });
    unsafe {
        let _ = ShowWindow(console.0, SW_MINIMIZE);
    }
    builder.build().unwrap().run_app(&mut shell).unwrap();
}

#[test]
fn shipped_shortcuts() {
    let cfg: Config = serde_json::from_str(include_str!("../../config/shell.json")).unwrap();
    let mut seen = std::collections::HashSet::new();
    for key in cfg
        .launcher
        .iter()
        .chain(cfg.apps.iter().flat_map(|a| &a.keys))
    {
        let (mods, vk) = shortcut(key);
        assert!(seen.insert((mods.0, vk)), "duplicate shortcut {key}");
    }
    assert!(
        cfg.launcher
            .iter()
            .any(|key| !shortcut(key).0.contains(MOD_WIN))
    );
}
