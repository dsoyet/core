#include <windows.h>

#include <cstdio>
#include <string>

// Standalone probe for the source patch. No hooks, Shell substitution,
// browser process modification or elevated file operations.
namespace base::win {
class ScopedHandle {
 public:
  explicit ScopedHandle(HANDLE file) : file_(file) {}
  ~ScopedHandle() { if (is_valid()) CloseHandle(file_); }
  ScopedHandle(const ScopedHandle&) = delete;
  ScopedHandle& operator=(const ScopedHandle&) = delete;
  bool is_valid() const { return file_ != INVALID_HANDLE_VALUE && file_; }
  HANDLE get() const { return file_; }
 private:
  HANDLE file_;
};
}  // namespace base::win

#include "../patches/chromium/winvos_download.inc"

int wmain(int argc, wchar_t** argv) {
  if (argc != 3) return 2;
  HRESULT rollback;
  HRESULT result = MoveWinVosDownload(argv[1], argv[2], &rollback);
  if (FAILED(rollback)) {
    std::fprintf(stderr, "Rollback failed: 0x%08lx\n",
                 static_cast<unsigned long>(rollback));
    return 2;
  }
  std::printf("0x%08lx\n", static_cast<unsigned long>(result));
  return FAILED(result) ? 1 : 0;
}
