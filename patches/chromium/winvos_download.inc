// Chromium 1783273. Only for ordinary, unannotated local NTFS downloads on
// WinVOS when the Shell copy engine cannot resolve its placeholder provider.
// DownloadFileImpl remains responsible for conflict policy and quarantine.
static bool IsValidationOS() {
  WCHAR edition[32];
  DWORD size = sizeof(edition);
  return RegGetValueW(HKEY_LOCAL_MACHINE,
                      L"SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion",
                      L"EditionID", RRF_RT_REG_SZ, nullptr, edition,
                      &size) == ERROR_SUCCESS &&
         wcscmp(edition, L"WinVOS") == 0;
}

static bool LocalDownloadFile(HANDLE file, const std::wstring& path) {
  WCHAR normalized[MAX_PATH + 4];
  const DWORD size = GetFinalPathNameByHandleW(file, normalized,
                                               ARRAYSIZE(normalized), 0);
  if (size < 4 || size >= ARRAYSIZE(normalized) ||
      _wcsicmp(normalized, (L"\\\\?\\" + path).c_str()) != 0)
    return false;

  BY_HANDLE_FILE_INFORMATION info = {};
  WCHAR fs[16];
  DWORD flags;
  constexpr DWORD required = FILE_NAMED_STREAMS | FILE_PERSISTENT_ACLS;
  return GetFileType(file) == FILE_TYPE_DISK &&
         GetFileInformationByHandle(file, &info) &&
         info.nNumberOfLinks == 1 &&
         !(info.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT |
                                    FILE_ATTRIBUTE_DIRECTORY |
                                    FILE_ATTRIBUTE_ENCRYPTED |
                                    FILE_ATTRIBUTE_OFFLINE)) &&
         GetVolumeInformationByHandleW(file, nullptr, 0, nullptr, nullptr, &flags,
                                       fs, ARRAYSIZE(fs)) &&
         wcscmp(fs, L"NTFS") == 0 && (flags & required) == required;
}

// Only the exclusively held CREATE_NEW handle can be rolled back safely.
// If both deletion methods fail, truncate the unannotated copy and report
// the cleanup failure even when truncation succeeds.
static HRESULT DiscardWinVosDownload(HANDLE file, DWORD error) {
#if defined(FILE_DISPOSITION_FLAG_DELETE) && NTDDI_VERSION >= NTDDI_WIN10_RS1
  FILE_DISPOSITION_INFO_EX remove = {FILE_DISPOSITION_FLAG_DELETE};
  if (SetFileInformationByHandle(file, FileDispositionInfoEx, &remove,
                                 sizeof(remove)))
    return S_OK;
  error = GetLastError();
#endif
  FILE_END_OF_FILE_INFO empty = {};
  if (!SetFileInformationByHandle(file, FileEndOfFileInfo, &empty,
                                  sizeof(empty)))
    return HRESULT_FROM_WIN32(GetLastError());
  return HRESULT_FROM_WIN32(error);
}

static HRESULT MoveWinVosDownload(const std::wstring& source,
                                  const std::wstring& destination,
                                  HRESULT* rollback) {
  *rollback = S_OK;
  const auto local = [](const std::wstring& path) {
    return (path.starts_with(L"C:\\") || path.starts_with(L"U:\\")) &&
           path.find(L':', 2) == std::wstring::npos &&
           path.find(L"\\..\\") == std::wstring::npos;
  };
  if (!IsValidationOS() || !local(source) || !local(destination))
    return E_ACCESSDENIED;

  base::win::ScopedHandle src(CreateFileW(
      source.c_str(), GENERIC_READ | DELETE, 0, nullptr, OPEN_EXISTING,
      FILE_FLAG_OPEN_REPARSE_POINT, nullptr));
  if (!src.is_valid())
    return HRESULT_FROM_WIN32(GetLastError());
  if (!LocalDownloadFile(src.get(), source))
    return E_ACCESSDENIED;

  // Never flatten an existing Zone.Identifier or other alternate stream.
  // A fresh Chromium download has only its default data stream here.
  alignas(FILE_STREAM_INFO) BYTE streams[512] = {};
  auto* stream = reinterpret_cast<FILE_STREAM_INFO*>(streams);
  if (!GetFileInformationByHandleEx(src.get(), FileStreamInfo, streams,
                                    sizeof(streams)) ||
      stream->NextEntryOffset || stream->StreamNameLength != 7 * sizeof(WCHAR) ||
      wmemcmp(stream->StreamName, L"::$DATA", 7) != 0)
    return HRESULT_FROM_WIN32(ERROR_NOT_SUPPORTED);

  // CREATE_NEW refuses conflicts, creates with the target directory's
  // inherited ACL, and keeps partial data inaccessible until commit.
  base::win::ScopedHandle dst(CreateFileW(
      destination.c_str(), GENERIC_WRITE | DELETE, 0, nullptr, CREATE_NEW,
      FILE_FLAG_OPEN_REPARSE_POINT, nullptr));
  if (!dst.is_valid())
    return HRESULT_FROM_WIN32(GetLastError());

  FILE_DISPOSITION_INFO remove = {TRUE}, retain = {FALSE};
  auto disposition = [](HANDLE file, FILE_DISPOSITION_INFO* action) {
    return SetFileInformationByHandle(file, FileDispositionInfo, action,
                                      sizeof(*action));
  };
  const bool valid_destination = LocalDownloadFile(dst.get(), destination);
  if (!disposition(dst.get(), &remove)) {
    const DWORD error = GetLastError();
    *rollback = DiscardWinVosDownload(dst.get(), error);
    return HRESULT_FROM_WIN32(error);
  }
  if (!valid_destination)
    return E_ACCESSDENIED;
  BYTE buffer[64 * 1024];
  for (;;) {
    DWORD count, written;
    if (!ReadFile(src.get(), buffer, sizeof(buffer), &count, nullptr))
      return HRESULT_FROM_WIN32(GetLastError());
    if (!count)
      break;
    if (!WriteFile(dst.get(), buffer, count, &written, nullptr))
      return HRESULT_FROM_WIN32(GetLastError());
    if (written != count)
      return HRESULT_FROM_WIN32(ERROR_DISK_FULL);
  }
  if (!FlushFileBuffers(dst.get()) || !disposition(dst.get(), &retain))
    return HRESULT_FROM_WIN32(GetLastError());
  if (!disposition(src.get(), &remove)) {
    const DWORD error = GetLastError();
    if (!disposition(dst.get(), &remove))
      *rollback = DiscardWinVosDownload(dst.get(), GetLastError());
    return HRESULT_FROM_WIN32(error);
  }
  return S_OK;
}
