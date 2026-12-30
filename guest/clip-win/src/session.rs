use std::{
    env, io,
    os::windows::ffi::OsStrExt,
    ptr::{null, null_mut},
};
use windows_sys::{
    Wdk::{
        Foundation::{NtQueryObject, OBJECT_ATTRIBUTES, OBJECT_NAME_INFORMATION},
        Storage::FileSystem::{
            NtOpenSymbolicLinkObject, NtQuerySymbolicLinkObject, RtlInitUnicodeStringEx,
        },
    },
    Win32::{
        Foundation::*,
        Security::*,
        Storage::FileSystem::*,
        System::{RemoteDesktop::*, StationsAndDesktops::*, Threading::*},
    },
    core::w,
};

pub fn check(ok: i32) -> io::Result<()> {
    if ok == 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}

pub fn active() -> bool {
    unsafe {
        let mut session = 0;
        let mut input = 0i32;
        let desk = GetThreadDesktop(GetCurrentThreadId());
        ProcessIdToSessionId(GetCurrentProcessId(), &mut session) != 0
            && session != 0
            && session == WTSGetActiveConsoleSessionId()
            && GetUserObjectInformationW(desk, UOI_IO, (&raw mut input).cast(), 4, null_mut()) != 0
            && input != 0
    }
}

// A numeric handle is valid only for the exact kernel device behind the fixed port.
fn verify_port(port: HANDLE) -> io::Result<()> {
    unsafe {
        let mut name = [0u16; 512];
        let mut buf = [0usize; 256];
        let mut path = UNICODE_STRING::default();
        RtlInitUnicodeStringEx(&mut path, w!(r"\GLOBAL??\com.redhat.spice.0"));
        let attr = OBJECT_ATTRIBUTES {
            Length: size_of::<OBJECT_ATTRIBUTES>() as u32,
            ObjectName: &mut path,
            Attributes: OBJ_CASE_INSENSITIVE,
            ..Default::default()
        };
        let mut link = null_mut();
        if NtOpenSymbolicLinkObject(&mut link, 1, &attr) < 0 {
            return Err(io::ErrorKind::NotFound.into());
        }
        let mut target = UNICODE_STRING {
            Buffer: name.as_mut_ptr(),
            Length: 0,
            MaximumLength: size_of_val(&name) as u16,
        };
        let status = NtQuerySymbolicLinkObject(link, &mut target, null_mut());
        CloseHandle(link);
        if status >= 0
            && NtQueryObject(
                port,
                1,
                buf.as_mut_ptr().cast(),
                size_of_val(&buf) as u32,
                null_mut(),
            ) >= 0
        {
            let object = &(*buf.as_ptr().cast::<OBJECT_NAME_INFORMATION>()).Name;
            if !object.Buffer.is_null()
                && std::slice::from_raw_parts(object.Buffer, object.Length as usize / 2)
                    == &name[..target.Length as usize / 2]
            {
                return Ok(());
            }
        }
        Err(io::ErrorKind::PermissionDenied.into())
    }
}

// The vioser raw PDO is exclusive and defaults to SYSTEM + Administrators.
// Hand off just its handle. Neither the clipboard nor the protocol runs elevated.
fn launch(
    token: HANDLE,
    admin: PSID,
    medium: PSID,
    medium_size: u32,
    port: HANDLE,
) -> io::Result<()> {
    unsafe {
        let disabled = SID_AND_ATTRIBUTES {
            Sid: admin,
            Attributes: 0,
        };
        let mut limited = null_mut();
        check(CreateRestrictedToken(
            token,
            LUA_TOKEN | DISABLE_MAX_PRIVILEGE,
            1,
            &disabled,
            0,
            null(),
            0,
            null(),
            &mut limited,
        ))?;
        let label = TOKEN_MANDATORY_LABEL {
            Label: SID_AND_ATTRIBUTES {
                Sid: medium,
                Attributes: 0x20,
            },
        };
        check(SetTokenInformation(
            limited,
            TokenIntegrityLevel,
            (&raw const label).cast(),
            size_of_val(&label) as u32 + medium_size,
        ))?;
        check(SetHandleInformation(
            port,
            HANDLE_FLAG_INHERIT,
            HANDLE_FLAG_INHERIT,
        ))?;
        let mut bytes = 0;
        InitializeProcThreadAttributeList(null_mut(), 1, 0, &mut bytes);
        let mut attrs = vec![0usize; bytes.div_ceil(size_of::<usize>())];
        let mut si = STARTUPINFOEXW::default();
        si.StartupInfo.cb = size_of::<STARTUPINFOEXW>() as u32;
        si.lpAttributeList = attrs.as_mut_ptr().cast();
        check(InitializeProcThreadAttributeList(
            si.lpAttributeList,
            1,
            0,
            &mut bytes,
        ))?;
        check(UpdateProcThreadAttribute(
            si.lpAttributeList,
            0,
            PROC_THREAD_ATTRIBUTE_HANDLE_LIST as usize,
            (&raw const port).cast(),
            size_of::<HANDLE>(),
            null_mut(),
            null(),
        ))?;
        let exe: Vec<_> = env::current_exe()?
            .as_os_str()
            .encode_wide()
            .chain([0])
            .collect();
        let mut cmd: Vec<_> = format!("clip-win.exe {}\0", port as usize)
            .encode_utf16()
            .collect();
        let mut pi = PROCESS_INFORMATION::default();
        let result = check(CreateProcessAsUserW(
            limited,
            exe.as_ptr(),
            cmd.as_mut_ptr(),
            null(),
            null(),
            1,
            EXTENDED_STARTUPINFO_PRESENT,
            null(),
            null(),
            &si.StartupInfo,
            &mut pi,
        ));
        DeleteProcThreadAttributeList(si.lpAttributeList);
        CloseHandle(limited);
        if result.is_ok() {
            CloseHandle(pi.hThread);
            CloseHandle(pi.hProcess);
        }
        result
    }
}

pub fn start() -> io::Result<Option<HANDLE>> {
    unsafe {
        let mut desk = [0u16; 64];
        check(GetUserObjectInformationW(
            GetThreadDesktop(GetCurrentThreadId()),
            UOI_NAME,
            desk.as_mut_ptr().cast(),
            size_of_val(&desk) as u32,
            null_mut(),
        ))?;
        if !active()
            || !String::from_utf16_lossy(&desk[..desk.iter().position(|&x| x == 0).unwrap_or(64)])
                .eq_ignore_ascii_case("Default")
        {
            return Err(io::ErrorKind::PermissionDenied.into());
        }
        let mut admin = [0u32; 18];
        let mut medium = [0u32; 18];
        let mut len = size_of_val(&medium) as u32;
        let mut is_admin = 0;
        check(CreateWellKnownSid(
            WinBuiltinAdministratorsSid,
            null_mut(),
            admin.as_mut_ptr().cast(),
            &mut len,
        ))?;
        check(CheckTokenMembership(
            null_mut(),
            admin.as_mut_ptr().cast(),
            &mut is_admin,
        ))?;
        len = size_of_val(&medium) as u32;
        check(CreateWellKnownSid(
            WinMediumLabelSid,
            null_mut(),
            medium.as_mut_ptr().cast(),
            &mut len,
        ))?;
        let mut token = null_mut();
        let rights = if is_admin != 0 {
            TOKEN_QUERY | TOKEN_DUPLICATE | TOKEN_ADJUST_DEFAULT | TOKEN_ASSIGN_PRIMARY
        } else {
            TOKEN_QUERY
        };
        check(OpenProcessToken(GetCurrentProcess(), rights, &mut token))?;
        let mut label = [0usize; 16];
        let mut returned = 0;
        check(GetTokenInformation(
            token,
            TokenIntegrityLevel,
            label.as_mut_ptr().cast(),
            size_of_val(&label) as u32,
            &mut returned,
        ))?;
        let sid = (*label.as_ptr().cast::<TOKEN_MANDATORY_LABEL>()).Label.Sid;
        let inherited = env::args().nth(1);
        if (is_admin == 0 && EqualSid(sid, medium.as_mut_ptr().cast()) == 0)
            || (is_admin != 0 && inherited.is_some())
        {
            return Err(io::ErrorKind::PermissionDenied.into());
        }
        let port = if let Some(arg) = inherited {
            let handle = arg
                .parse::<usize>()
                .map_err(|_| io::ErrorKind::InvalidInput)? as HANDLE;
            verify_port(handle)?;
            check(SetHandleInformation(handle, HANDLE_FLAG_INHERIT, 0))?;
            handle
        } else {
            let handle = CreateFileW(
                w!(r"\\.\Global\com.redhat.spice.0"),
                GENERIC_READ | GENERIC_WRITE,
                0,
                null(),
                OPEN_EXISTING,
                FILE_FLAG_OVERLAPPED,
                null_mut(),
            );
            if handle == INVALID_HANDLE_VALUE {
                return Err(io::Error::last_os_error());
            }
            handle
        };
        if is_admin != 0 {
            launch(
                token,
                admin.as_mut_ptr().cast(),
                medium.as_mut_ptr().cast(),
                len,
                port,
            )?;
            CloseHandle(port);
            CloseHandle(token);
            return Ok(None);
        }
        CloseHandle(token);
        Ok(Some(port))
    }
}
