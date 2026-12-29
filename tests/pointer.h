/* Count actual relative movements from the VM's mouse, even when the
 * pointer is outside the client area. Only listen in the foreground. */
static inline int watch_pointer(HWND window) {
    RAWINPUTDEVICE mouse = {1, 2, 0, window};
    return RegisterRawInputDevices(&mouse, 1, sizeof(mouse));
}

static inline int pointer_changed(LPARAM handle) {
    RAWINPUT event;
    UINT size = sizeof(event);
    if (GetRawInputData((HRAWINPUT)handle, RID_INPUT, &event, &size,
                        sizeof(RAWINPUTHEADER)) == (UINT)-1 ||
        event.header.dwType != RIM_TYPEMOUSE) return 0;
    LONG x = event.data.mouse.lLastX, y = event.data.mouse.lLastY;
    if (!x && !y) return 0;
    printf("motion=%ld,%ld\n", x, y);
    return 1;
}
