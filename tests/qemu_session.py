def require_exclusive(pid=None):
    """Check other QEMU instances without spawning tasklist for each desktop frame."""
    import ctypes as c
    from ctypes import wintypes as w

    class Entry(c.Structure):
        _fields_ = [("size", w.DWORD), ("usage", w.DWORD), ("pid", w.DWORD),
                    ("heap", c.c_size_t), ("module", w.DWORD), ("threads", w.DWORD),
                    ("parent", w.DWORD), ("priority", w.LONG), ("flags", w.DWORD),
                    ("name", w.WCHAR * 260)]

    kernel = c.WinDLL("kernel32", use_last_error=True)
    kernel.CreateToolhelp32Snapshot.restype = w.HANDLE
    handle = w.HANDLE(kernel.CreateToolhelp32Snapshot(2, 0))  # TH32CS_SNAPPROCESS
    if handle.value == w.HANDLE(-1).value:
        raise c.WinError(c.get_last_error())
    try:
        entry = Entry(size=c.sizeof(Entry))
        found = []
        more = kernel.Process32FirstW(handle, c.byref(entry))
        while more:
            if entry.name.lower() == "qemu-system-x86_64.exe":
                found.append(entry.pid)
            more = kernel.Process32NextW(handle, c.byref(entry))
        if c.get_last_error() != 18:  # ERROR_NO_MORE_FILES
            raise c.WinError(c.get_last_error())
        if found != ([] if pid is None else [pid]):
            raise RuntimeError("Exclusive QEMU session required")
    finally:
        kernel.CloseHandle(handle)
