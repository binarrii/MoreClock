import AppKit
import Darwin

let ipcReadFD = dup(STDIN_FILENO)
let ipcWriteFD = dup(STDOUT_FILENO)
let devNull = open("/dev/null", O_RDONLY)
if devNull >= 0 {
    _ = dup2(devNull, STDIN_FILENO)
    _ = close(devNull)
}
_ = dup2(STDERR_FILENO, STDOUT_FILENO)
_ = fcntl(ipcReadFD, F_SETFD, FD_CLOEXEC)
_ = fcntl(ipcWriteFD, F_SETFD, FD_CLOEXEC)

let app = NSApplication.shared
let delegate = SettingsAppDelegate(readFD: ipcReadFD, writeFD: ipcWriteFD)
app.delegate = delegate
app.run()
